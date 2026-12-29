import Combine
import Foundation

final class OfflineSessionSync: @unchecked Sendable {
    private enum Outcome {
        case synced
        case offline
        case later
        case failed
    }

    private let dataManager: DataManager
    private let transactionManager: TransactionManager
    private let chunkUploader: ChunkUploader
    private let networkMonitor: NetworkMonitoring
    private let logger: Logger
    private weak var delegate: EkaScribeDelegate?
    private let pollRounds: Int
    private let now: () -> Int
    private let activeSessionId: () -> String?
    private let currentOwnerId: () -> String?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    static let maxAgeMs = 24 * 60 * 60 * 1000
    static let expiredMessage = "The recording could not be uploaded within 24 hours and was deleted from this phone."

    private let lock = NSLock()
    private var isRunning = false
    private var runAgain = false
    private var isStopped = false
    private var syncingId: String?
    private var cancellable: AnyCancellable?

    init(
        dataManager: DataManager,
        transactionManager: TransactionManager,
        chunkUploader: ChunkUploader,
        networkMonitor: NetworkMonitoring,
        logger: Logger,
        delegate: EkaScribeDelegate?,
        pollRounds: Int = 20,
        now: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
        activeSessionId: @escaping () -> String? = { nil },
        currentOwnerId: @escaping () -> String? = { nil }
    ) {
        self.dataManager = dataManager
        self.transactionManager = transactionManager
        self.chunkUploader = chunkUploader
        self.networkMonitor = networkMonitor
        self.logger = logger
        self.delegate = delegate
        self.pollRounds = pollRounds
        self.now = now
        self.activeSessionId = activeSessionId
        self.currentOwnerId = currentOwnerId
    }

    func start() {
        cancellable = networkMonitor.connectivity
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.syncPending() }
        Task { [weak self] in
            guard let self else { return }
            await self.recoverInterruptedStops()
            self.syncPending()
        }
    }

    /// Queues sessions whose stop was still running when the app was killed. `SessionManager` marks a
    /// session `stopInFlight` for the whole stop (upload, end, commit, poll) and clears the mark when the
    /// stop finishes, so a mark found here belongs to a process that no longer runs.
    func recoverInterruptedStops() async {
        let activeId = activeSessionId()
        let records = (try? await dataManager.getAllSessions()) ?? []
        for record in records where record.sessionId != activeId
            && !Self.settledStages.contains(record.uploadStage) {
            guard OfflineSessionPayload.decode(record.metadata)?.stopInFlight == true else { continue }
            let sessionId = record.sessionId
            logger.info("OfflineSync", "recovering interrupted stop session=\(sessionId) stage=\(record.uploadStage) state=\(record.state)")
            await dataManager.updateOfflinePayload(sessionId) { payload in
                payload.stopInFlight = nil
                payload.awaitingSync = true
                payload.syncError = nil
            }
            try? await dataManager.updateSessionState(sessionId, SessionState.completed.rawValue)
            SessionEventEmitter(delegate: delegate, scribe: EkaScribe.shared, sessionId: sessionId)
                .emit(.sessionQueuedForSync, .info, "Session stop was interrupted; finishing it in the background")
        }
    }

    func stop() {
        lock.withLock { isStopped = true }
        cancellable = nil
        delegate = nil
    }

    private func canSync(_ record: SessionRecord) -> Bool {
        !lock.withLock { isStopped } && record.belongs(to: currentOwnerId())
    }

    var currentSyncingId: String? {
        lock.withLock { syncingId }
    }

    func syncPending() {
        logger.info("OfflineSync", "sync pending requested connected=\(networkMonitor.isConnected)")
        let shouldStart: Bool = lock.withLock {
            if isRunning {
                runAgain = true
                return false
            }
            isRunning = true
            return true
        }
        guard shouldStart else { return }
        Task { [weak self] in
            guard let self else { return }
            repeat {
                lock.withLock { self.runAgain = false }
                await runPass()
            } while lock.withLock({
                if self.runAgain { return true }
                self.isRunning = false
                return false
            })
            let finished: [CheckedContinuation<Void, Never>] = lock.withLock {
                guard !self.isRunning else { return [] }
                defer { self.waiters.removeAll() }
                return self.waiters
            }
            finished.forEach { $0.resume() }
        }
    }

    func syncPendingAndWait() async {
        await withCheckedContinuation { continuation in
            lock.withLock { waiters.append(continuation) }
            syncPending()
        }
    }

    func hasPendingSync() async -> Bool {
        await pendingRecords().contains { $0.1.awaitingSync }
    }

    func expireStaleSessions() async {
        let cutoff = now() - Self.maxAgeMs
        let activeId = activeSessionId()
        let records = (try? await dataManager.getAllSessions()) ?? []
        for record in records where record.createdAt < cutoff
            && record.sessionId != activeId
            && record.uploadStage != TransactionStage.completed.rawValue {
            let sessionId = record.sessionId
            let payload = OfflineSessionPayload.decode(record.metadata)
            for chunk in (try? await dataManager.getAllChunks(sessionId: sessionId)) ?? [] {
                removeFile(chunk.filePath)
            }
            if let path = payload?.fullAudioPath {
                removeFile(path)
            }
            guard !Self.settledStages.contains(record.uploadStage) else { continue }
            try? await dataManager.updateUploadStage(sessionId, TransactionStage.failure.rawValue)
            guard payload?.awaitingSync == true else { continue }
            await dataManager.updateOfflinePayload(sessionId) { payload in
                payload.awaitingSync = false
                payload.syncError = Self.expiredMessage
            }
            logger.warn("OfflineSync", "Session \(sessionId) expired before it could be uploaded")
            guard record.belongs(to: currentOwnerId()) else { continue }
            SessionEventEmitter(delegate: delegate, scribe: EkaScribe.shared, sessionId: sessionId)
                .emit(.sessionSyncFailed, .error, Self.expiredMessage)
            delegate?.scribe(EkaScribe.shared, didFailSyncingSession: sessionId, error: ScribeError(code: .sessionExpired, message: Self.expiredMessage))
        }
    }

    private func removeFile(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        do {
            try FileManager.default.removeItem(atPath: path)
        } catch {
            logger.warn("OfflineSync", "Could not delete \(path): \(error)")
        }
    }

    private static let settledStages: Set<String> = [
        TransactionStage.cancelled.rawValue,
        TransactionStage.completed.rawValue,
        TransactionStage.failure.rawValue,
        TransactionStage.error.rawValue
    ]

    func pendingRecords() async -> [(SessionRecord, OfflineSessionPayload)] {
        let records = (try? await dataManager.getAllSessions()) ?? []
        let owner = currentOwnerId()
        return records
            .filter { $0.belongs(to: owner) }
            .compactMap { record -> (SessionRecord, OfflineSessionPayload)? in
                guard !Self.settledStages.contains(record.uploadStage),
                      let payload = OfflineSessionPayload.decode(record.metadata),
                      payload.awaitingSync || payload.syncError != nil else { return nil }
                return (record, payload)
            }
            .sorted { $0.0.createdAt < $1.0.createdAt }
    }

    private func runPass() async {
        logger.debug("OfflineSync", "sync pass start")
        await expireStaleSessions()
        for (record, payload) in await pendingRecords() where payload.awaitingSync {
            guard networkMonitor.isConnected, canSync(record) else { return }
            lock.withLock { syncingId = record.sessionId }
            let outcome = await sync(record, payload: payload)
            lock.withLock { syncingId = nil }
            if case .offline = outcome { return }
        }
    }

    private func sync(_ record: SessionRecord, payload: OfflineSessionPayload) async -> Outcome {
        logger.info("OfflineSync", "sync session=\(record.sessionId) stage=\(record.uploadStage)")
        let sessionId = record.sessionId
        let emitter = SessionEventEmitter(delegate: delegate, scribe: EkaScribe.shared, sessionId: sessionId)
        emitter.emit(.sessionSyncStarted, .info, "Syncing session saved on device")
        delegate?.scribe(EkaScribe.shared, didStartSyncingSession: sessionId)

        if record.uploadStage == TransactionStage.initialize.rawValue {
            let folderName = record.folderName ?? TransactionManager.defaultFolderName()
            let result = await transactionManager.initTransaction(
                sessionId: sessionId,
                sessionConfig: payload.sessionConfig,
                folderName: folderName
            )
            switch result {
            case .success(_, let bid):
                emitter.emit(.createSessionSuccess, .success, "Session created while syncing", ["folderName": folderName, "bid": bid])
            case .error(let message, let code):
                if Self.isRetryLater(code) { return .offline }
                emitter.emit(.createSessionFailed, .error, "Create session failed: \(message)", ["error": message])
                return await fail(sessionId, emitter: emitter, code: code ?? .initTransactionFailed, message: message)
            }
        }

        guard canSync(record) else { return .later }
        if let prepare = EkaScribe.shared.prepareSyncedSession {
            await prepare(sessionId)
        }

        var endedNow = false
        if await stage(of: sessionId) == .stop {
            let chunks = (try? await dataManager.getAllChunks(sessionId: sessionId)) ?? []
            if chunks.isEmpty {
                try? await dataManager.updateUploadStage(sessionId, TransactionStage.failure.rawValue)
                return await fail(sessionId, emitter: emitter, code: .noAudioRecorded, message: SessionManager.noAudioMessage)
            }
            let uploaded = await transactionManager.retryFailedUploads(sessionId: sessionId) { name, type, message, metadata in
                emitter.emit(name, type, message, metadata)
            }
            guard uploaded else {
                logger.warn("OfflineSync", "Chunks still pending for \(sessionId)")
                return networkMonitor.isConnected ? .later : .offline
            }
            guard canSync(record) else { return .later }
            let stopResult = await transactionManager.stopTransaction(sessionId: sessionId)
            if case .error(let message, let code) = stopResult {
                if Self.isRetryLater(code) { return .offline }
                emitter.emit(.endSessionFailed, .error, "End session failed: \(message)", ["error": message])
                return await fail(sessionId, emitter: emitter, code: .stopTransactionFailed, message: message)
            }
            emitter.emit(.endSessionSuccess, .success, "End session success")
            endedNow = true
        }

        guard canSync(record) else { return .later }
        if await stage(of: sessionId) == .commit {
            let commitResult = await transactionManager.commitTransaction(sessionId: sessionId)
            if case .error(let message, let code) = commitResult {
                if Self.isRetryLater(code) { return .offline }
                emitter.emit(.commitTransactionFailed, .error, "Commit transaction failed: \(message)", ["error": message])
                return await fail(sessionId, emitter: emitter, code: .commitTransactionFailed, message: message)
            }
        }

        guard canSync(record) else { return .later }
        if endedNow {
            await patchAudioDuration(sessionId, payload: payload, emitter: emitter)
            uploadFullAudio(sessionId, payload: payload)
        }

        switch await pollUntilSettled(sessionId) {
        case .success(let response):
            await markSettled(sessionId)
            try? await dataManager.updateSessionState(sessionId, SessionState.completed.rawValue)
            let result = SessionManager.mapToSessionResult(sessionId: sessionId, response)
            emitter.emit(.sessionSynced, .success, "Session synced")
            delegate?.scribe(EkaScribe.shared, didSyncSession: sessionId, result: result)
            return .synced
        case .failed(let message):
            await markSettled(sessionId)
            emitter.emit(.sessionSyncFailed, .error, message)
            delegate?.scribe(EkaScribe.shared, didFailSyncingSession: sessionId, error: ScribeError(code: .transcriptionFailed, message: message))
            return .failed
        case .timeout:
            logger.warn("OfflineSync", "Note not ready yet for \(sessionId); checking again on the next run")
            emitter.emit(.pollResultTimeout, .info, "Note not ready yet", ["phase": "output"])
            return .later
        }
    }

    private func pollUntilSettled(_ sessionId: String) async -> TransactionPollResult {
        for _ in 0..<pollRounds {
            let result = await transactionManager.pollResult(sessionId: sessionId, templateId: nil)
            guard case .timeout = result else { return result }
            guard networkMonitor.isConnected, !lock.withLock({ isStopped }) else { return .timeout }
        }
        return .timeout
    }

    private func markSettled(_ sessionId: String) async {
        logger.info("OfflineSync", "settled session=\(sessionId)")
        await dataManager.updateOfflinePayload(sessionId) { payload in
            payload.awaitingSync = false
            payload.syncError = nil
        }
    }

    private static func isRetryLater(_ code: ErrorCode?) -> Bool {
        code == .networkUnavailable || code == .authenticationRequired
    }

    private func stage(of sessionId: String) async -> TransactionStage? {
        guard let record = try? await dataManager.getSession(sessionId) else { return nil }
        return TransactionStage(rawValue: record.uploadStage)
    }

    private func fail(_ sessionId: String, emitter: SessionEventEmitter, code: ErrorCode, message: String) async -> Outcome {
        logger.error("OfflineSync", "sync failed session=\(sessionId) code=\(code) message=\(message)")
        await dataManager.updateOfflinePayload(sessionId) { payload in
            payload.awaitingSync = false
            payload.syncError = message
        }
        emitter.emit(.sessionSyncFailed, .error, message)
        delegate?.scribe(EkaScribe.shared, didFailSyncingSession: sessionId, error: ScribeError(code: code, message: message))
        return .failed
    }

    private func patchAudioDuration(_ sessionId: String, payload: OfflineSessionPayload, emitter: SessionEventEmitter) async {
        var seconds = payload.audioDurationSec ?? 0
        if seconds == 0 {
            let chunks = (try? await dataManager.getAllChunks(sessionId: sessionId)) ?? []
            seconds = chunks.reduce(0) { $0 + $1.durationMs } / 1000
        }
        guard seconds > 0 else { return }
        var data: [String: ScribeJSONValue] = [:]
        for (key, value) in TransactionManager.additionalData(for: payload.sessionConfig) ?? [:] {
            data[key] = .string(value)
        }
        data["audio_duration"] = .number(Double(seconds))
        if case .failure(let error) = await EkaScribe.shared.patchSessionAdditionalData(sessionId, additionalData: .object(data)) {
            logger.warn("OfflineSync", "Audio duration patch failed: \(error)")
            emitter.emit(.updateAudioDurationFailed, .error, "Update audio duration failed: \(error)", [
                "durationSeconds": "\(seconds)",
                "error": "\(error)"
            ])
        } else {
            emitter.emit(.updateAudioDurationSuccess, .success, "Audio duration updated", ["durationSeconds": "\(seconds)"])
        }
    }

    private func uploadFullAudio(_ sessionId: String, payload: OfflineSessionPayload) {
        guard let path = payload.fullAudioPath, FileManager.default.fileExists(atPath: path) else { return }
        Task { [dataManager, chunkUploader, logger] in
            guard let record = try? await dataManager.getSession(sessionId) else { return }
            let format = EncodedChunk.AudioFormat.from(filePath: path)
            let metadata = UploadMetadata(
                chunkId: "\(sessionId)_full",
                sessionId: sessionId,
                chunkIndex: Int.max,
                fileName: "full_audio.\(format.fileExtension)_",
                folderName: record.folderName ?? "",
                bid: record.bid ?? "",
                mimeType: format.mimeType
            )
            if case .failure(let error, _) = await chunkUploader.upload(file: URL(fileURLWithPath: path), metadata: metadata) {
                logger.warn("OfflineSync", "Full audio upload failed: \(error)")
            }
        }
    }
}
