import Combine
import Foundation
import UIKit

final class SessionManager: @unchecked Sendable {
    private let config: EkaScribeConfig
    private let dataManager: DataManager
    private let pipelineFactory: PipelineCreating
    private let transactionManager: TransactionManaging
    private let chunkUploader: ChunkUploader
    private let timeProvider: TimeProvider
    private let logger: Logger

    private let stateSubject = CurrentValueSubject<SessionState, Never>(.idle)
    var stateFlow: AnyPublisher<SessionState, Never> { stateSubject.eraseToAnyPublisher() }
    var currentState: SessionState { stateSubject.value }

    // Stable flows that survive pipeline lifecycle (matching Android)
    private let voiceActivitySubject = PassthroughSubject<VoiceActivityData, Never>()
    private let audioQualitySubject = PassthroughSubject<AudioQualityMetrics, Never>()
    var voiceActivityFlow: AnyPublisher<VoiceActivityData, Never> { voiceActivitySubject.eraseToAnyPublisher() }
    var audioQualityFlow: AnyPublisher<AudioQualityMetrics, Never> { audioQualitySubject.eraseToAnyPublisher() }

    private var activeSessionId: String?
    private var activeSessionConfig: SessionConfig?
    private(set) var pipeline: PipelineProtocol?
    private weak var delegate: EkaScribeDelegate?
    private var eventEmitter: SessionEventEmitter?
    private var stopTask: Task<Void, Never>?
    private var flowCancellables: Set<AnyCancellable> = []
    private(set) var lastFullAudioPath: String?
    private let micPermissionChecker: MicPermissionChecker
    private let networkMonitor: NetworkMonitoring?
    private var isOfflineSession = false
    private let offlineLock = NSLock()
    private var reconnectCancellable: AnyCancellable?
    private var reconnectTask: Task<Void, Never>?
    private var isReconnecting = false
    private var destroyed = false
    private var isDestroyed: Bool { offlineLock.withLock { destroyed } }
    private var accumulatedMs: Int = 0
    private var segmentStartMs: Int?
    private var monitorTask: Task<Void, Never>?
    private var nextPromptMs: Int = 0
    private var awaitingAnswerSinceMs: Int?
    private var lowBatteryRaised = false

    var activeId: String? { activeSessionId }

    var recordedDurationMs: Int {
        accumulatedMs + (segmentStartMs.map { timeProvider.nowMillis() - $0 } ?? 0)
    }

    init(
        config: EkaScribeConfig,
        dataManager: DataManager,
        pipelineFactory: PipelineCreating,
        transactionManager: TransactionManaging,
        chunkUploader: ChunkUploader,
        timeProvider: TimeProvider,
        logger: Logger,
        micPermissionChecker: MicPermissionChecker = DefaultMicPermissionChecker(),
        networkMonitor: NetworkMonitoring? = nil
    ) {
        self.config = config
        self.dataManager = dataManager
        self.pipelineFactory = pipelineFactory
        self.transactionManager = transactionManager
        self.chunkUploader = chunkUploader
        self.timeProvider = timeProvider
        self.logger = logger
        self.micPermissionChecker = micPermissionChecker
        self.networkMonitor = networkMonitor
    }

    private var isOnline: Bool { networkMonitor?.isConnected ?? true }

    static let noAudioMessage = "No audio was recorded. Record the visit again."

    func setDelegate(_ delegate: EkaScribeDelegate) {
        self.delegate = delegate
    }

    func start(
        sessionConfig: SessionConfig,
        onStart: (String) -> Void,
        onError: (ScribeError) -> Void
    ) async {
        guard await micPermissionChecker.checkMicPermission() else {
            onError(ScribeError(code: .micPermissionDenied, message: "Microphone permission denied"))
            return
        }
        guard !isDestroyed else { return }

        let current = currentState
        if current != .idle {
            if current == .completed || current == .error {
                // Previous session ended — clean up and reset
                cleanup()
                transition(to: .idle)
            } else {
                onError(ScribeError(code: .sessionAlreadyActive, message: "Cannot start new session from state: \(current.rawValue). Stop the current session first."))
                return
            }
        }

        transition(to: .starting)

        let sessionId = IdGenerator.sessionId()
        activeSessionId = sessionId
        activeSessionConfig = sessionConfig
        eventEmitter = SessionEventEmitter(delegate: delegate, scribe: EkaScribe.shared, sessionId: sessionId)
        eventEmitter?.emit(.sessionStartInitiated, .info, "Session start initiated")

        let folderName = TransactionManager.defaultFolderName()

        let session = SessionRecord(
            sessionId: sessionId,
            createdAt: timeProvider.nowMillis(),
            updatedAt: timeProvider.nowMillis(),
            state: SessionState.starting.rawValue,
            chunkCount: 0,
            mode: sessionConfig.mode,
            ownerId: config.tokenStorage.currentOwnerId(),
            metadata: nil,
            uploadStage: TransactionStage.initialize.rawValue,
            sessionMetadata: nil,
            folderName: folderName,
            bid: nil
        )
        try? await dataManager.saveSession(session)
        if let metadata = SessionPatientMetadata(sessionConfig.patientDetails).encoded {
            try? await dataManager.updateSessionMetadata(sessionId, metadata)
        }
        try? await dataManager.updateSessionPayload(sessionId, OfflineSessionPayload(sessionConfig).encoded)

        let initResult: TransactionResult = isOnline
            ? await transactionManager.initTransaction(sessionId: sessionId, sessionConfig: sessionConfig, folderName: folderName)
            : .error(message: "Network unavailable", code: .networkUnavailable)

        guard !isDestroyed else {
            await abandonStart(sessionId: sessionId)
            return
        }

        switch initResult {
        case .success(_, let bid):
            isOfflineSession = false
            eventEmitter?.emit(.createSessionSuccess, .success, "Create session success", ["folderName": folderName, "bid": bid])
            await startPipeline(sessionId: sessionId, folderName: folderName, bid: bid, onStart: onStart, onError: onError)

        case .error(let message, .networkUnavailable):
            isOfflineSession = true
            eventEmitter?.emit(.recordingOffline, .info, "Recording offline: \(message)")
            await startPipeline(sessionId: sessionId, folderName: folderName, bid: "", onStart: onStart, onError: onError)
            if pipeline != nil {
                watchForReconnect(sessionId: sessionId, folderName: folderName)
            }

        case .error(let message, let code):
            transition(to: .error)
            let error = ScribeError(code: code ?? .initTransactionFailed, message: message)
            delegate?.scribe(EkaScribe.shared, didFailWithError: error)
            onError(error)
            eventEmitter?.emit(.createSessionFailed, .error, "Create session failed: \(message)", ["error": message])
        }
    }

    private func startPipeline(
        sessionId: String,
        folderName: String,
        bid: String,
        onStart: (String) -> Void,
        onError: (ScribeError) -> Void
    ) async {
        pipeline = pipelineFactory.create(
            sessionId: sessionId,
            folderName: folderName,
            bid: bid,
            deferUploads: isOfflineSession,
            onEvent: { [weak self] name, type, message, metadata in
                self?.eventEmitter?.emit(name, type, message, metadata)
            }
        )

        do {
            try pipeline?.start()
        } catch {
            transition(to: .error)
            let scribeError = (error as? ScribeException).map { ScribeError(code: $0.code, message: $0.message) }
                ?? ScribeError(code: .recorderSetupFailed, message: "The microphone couldn't start. Try again.")
            delegate?.scribe(EkaScribe.shared, didFailWithError: scribeError)
            onError(scribeError)
            eventEmitter?.emit(.recorderSetupFailed, .error, "\(scribeError.code.rawValue): \(scribeError.message)", ["error": error.localizedDescription])
            cleanup()
            return
        }

        guard !isDestroyed else {
            await abandonStart(sessionId: sessionId)
            return
        }

        startFlowCollection()
        startClock()

        transition(to: .recording)
        delegate?.scribe(EkaScribe.shared, didStartSession: sessionId)
        eventEmitter?.emit(.recordingStarted, .success, "Recording started")
        onStart(sessionId)
    }

    private func abandonStart(sessionId: String) async {
        cleanup()
        try? await dataManager.updateUploadStage(sessionId, TransactionStage.cancelled.rawValue)
    }

    /// Paused because a call or another app took the mic (not by the user).
    private var pausedForMic = false

    enum PauseReason: String {
        case user = "USER"
        case micInUse = "MIC_IN_USE"
        case noResponse = "NO_RESPONSE"
    }

    func pause(reason: PauseReason = .user) {
        logger.info("SessionManager", "pause requested session=\(activeSessionId ?? "nil") state=\(currentState.rawValue) reason=\(reason.rawValue)")
        guard currentState == .recording else { return }
        pipeline?.pause()
        pauseClock()
        pausedForMic = reason == .micInUse
        transition(to: .paused)
        eventEmitter?.emit(.sessionPaused, .info, "Session paused", ["reason": reason.rawValue])
        if let id = activeSessionId {
            delegate?.scribe(EkaScribe.shared, didPauseSession: id)
        }
    }

    private var isResuming = false

    func resume() {
        logger.info("SessionManager", "resume requested session=\(activeSessionId ?? "nil") state=\(currentState.rawValue)")
        guard currentState == .paused, !isResuming else { return }
        isResuming = true
        // Resuming reactivates the AVAudioSession, which blocks and must not run on the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let result = Result<Void, Error> { _ = try self.pipeline?.resume() }
            DispatchQueue.main.async { [weak self] in
                self?.finishResume(result)
            }
        }
    }

    private func finishResume(_ result: Result<Void, Error>) {
        isResuming = false
        guard currentState == .paused else { return }
        do {
            try result.get()
        } catch {
            // The mic is still taken (call in progress, or another app): stay paused and say why.
            let message = (error as? ScribeException)?.message ?? "The microphone couldn't start. Try again."
            logger.warn("SessionManager", "resume failed: \(message)")
            eventEmitter?.emit(.recorderSetupFailed, .error, "Resume failed: \(message)", ["error": error.localizedDescription])
            pausedForMic = true
            raise(.micInUse)
            return
        }
        pausedForMic = false
        resumeClock()
        transition(to: .recording)
        eventEmitter?.emit(.sessionResumed, .info, "Session resumed")
        if let id = activeSessionId {
            delegate?.scribe(EkaScribe.shared, didResumeSession: id)
        }
    }

    func stop() {
        logger.info("SessionManager", "stop requested session=\(activeSessionId ?? "nil") state=\(currentState.rawValue)")
        guard [.recording, .paused].contains(currentState) else { return }
        stopMonitor()
        transition(to: .stopping)
        eventEmitter?.emit(.sessionStopInitiated, .info, "Session stop initiated")

        let backgroundTask = BackgroundTaskGuard(name: "EkaScribe.stopSession", logger: logger)
        stopTask = Task { [weak self] in
            guard let self, let sessionId = self.activeSessionId else {
                backgroundTask.end()
                return
            }
            // Marks the stop as in flight on disk. If the app is killed before `runStop` returns,
            // the next launch finds the mark and finishes the upload, end and poll for this session.
            await self.dataManager.updateOfflinePayload(sessionId) { $0.stopInFlight = true }
            await self.runStop(sessionId: sessionId)
            if !self.isDestroyed {
                await self.dataManager.updateOfflinePayload(sessionId) { $0.stopInFlight = nil }
            }
            self.cleanup()
            backgroundTask.end()
        }
    }

    private func runStop(sessionId: String) async {
        self.reconnectCancellable = nil
        let stillOffline = self.offlineLock.withLock {
            if self.isOfflineSession { self.reconnectTask?.cancel() }
            return self.isOfflineSession
        }
        if !stillOffline {
            await self.reconnectTask?.value
        }

        let fullAudioResult = await self.pipeline?.stop()
        let recordedSec = self.recordedDurationMs / 1000
        await self.dataManager.updateOfflinePayload(sessionId) { payload in
            payload.fullAudioPath = fullAudioResult?.filePath
            payload.audioDurationSec = recordedSec > 0 ? recordedSec : nil
        }
        guard !self.isDestroyed else { return }
        let chunkCount = (try? await self.dataManager.getChunkCount(sessionId: sessionId)) ?? 0
        self.eventEmitter?.emit(.pipelineStopped, .info, "Pipeline stopped", ["chunkCount": "\(chunkCount)"])
        self.delegate?.scribe(EkaScribe.shared, didStopSession: sessionId, chunkCount: chunkCount)

        if stillOffline {
            if chunkCount == 0 {
                try? await self.dataManager.updateUploadStage(sessionId, TransactionStage.failure.rawValue)
                self.handleError(sessionId: sessionId, code: .noAudioRecorded, message: Self.noAudioMessage)
                return
            }
            await self.queueForSync(sessionId: sessionId, fullAudio: fullAudioResult)
            return
        }

        self.transition(to: .processing)

        self.eventEmitter?.emit(.uploadRetryStarted, .info, "Retrying uploads")
        let allUploaded = await self.transactionManager.retryFailedUploads(
            sessionId: sessionId,
            onChunkEvent: { [weak self] name, type, message, metadata in
                self?.eventEmitter?.emit(name, type, message, metadata)
            }
        )
        self.eventEmitter?.emit(
            .uploadRetryCompleted,
            allUploaded ? .success : .error,
            "Upload retry \(allUploaded ? "success" : "partial")"
        )

        guard !self.isDestroyed else { return }
        if !allUploaded {
            if !self.isOnline {
                await self.queueForSync(sessionId: sessionId, fullAudio: fullAudioResult)
                return
            }
            self.handleError(sessionId: sessionId, code: .retryExhausted, message: "Not all chunks uploaded")
            return
        }

        let stopResult = await self.transactionManager.stopTransaction(sessionId: sessionId)
        guard !self.isDestroyed else { return }
        if case .error(_, .networkUnavailable) = stopResult {
            await self.queueForSync(sessionId: sessionId, fullAudio: fullAudioResult)
            return
        }
        guard case .success = stopResult else {
            let message: String
            if case .error(let errorMessage, _) = stopResult {
                message = errorMessage
            } else {
                message = "Stop failed"
            }
            self.eventEmitter?.emit(.endSessionFailed, .error, "End session failed: \(message)", ["error": message])
            self.handleError(sessionId: sessionId, code: .stopTransactionFailed, message: message)
            return
        }
        self.eventEmitter?.emit(.endSessionSuccess, .success, "End session success")
        self.patchAudioDuration(sessionId: sessionId)

        let needsCommit = (try? await self.dataManager.getSession(sessionId))?.uploadStage == TransactionStage.commit.rawValue
        guard !self.isDestroyed else { return }
        let commitResult = await self.transactionManager.commitTransaction(sessionId: sessionId)
        guard !self.isDestroyed else { return }
        if case .error(_, .networkUnavailable) = commitResult {
            await self.queueForSync(sessionId: sessionId, fullAudio: fullAudioResult)
            return
        }
        guard case .success = commitResult else {
            let message: String
            if case .error(let errorMessage, _) = commitResult {
                message = errorMessage
            } else {
                message = "Commit failed"
            }
            self.eventEmitter?.emit(.commitTransactionFailed, .error, "Commit transaction failed: \(message)", ["error": message])
            self.handleError(sessionId: sessionId, code: .commitTransactionFailed, message: message)
            return
        }
        if needsCommit {
            self.eventEmitter?.emit(.commitTransactionSuccess, .success, "Commit transaction success")
        }

        // ── Phase 1: Poll for transcript ──
        let transcriptPollResult = await self.transactionManager.pollResult(
            sessionId: sessionId, templateId: "transcript"
        )
        guard !self.isDestroyed else { return }

        var readyTranscript: SessionResult?
        switch transcriptPollResult {
        case .success(let response):
            let transcriptResult = Self.mapToTranscriptResult(sessionId: sessionId, response)
            readyTranscript = transcriptResult
            self.delegate?.scribe(EkaScribe.shared, didReadyTranscript: sessionId, result: transcriptResult)
            self.eventEmitter?.emit(.transcriptReady, .success, "Transcript ready")

            // Mark session COMPLETED after transcript so client can start a new session
            try? await self.dataManager.updateSessionState(sessionId, SessionState.completed.rawValue)
            self.transition(to: .completed)

        case .failed(let error):
            self.logger.warn("SessionManager", "Transcript poll failed: \(error), proceeding to full output")
            self.eventEmitter?.emit(.pollResultFailed, .error, "Transcript poll failed: \(error)", ["error": error, "phase": "transcript"])

        case .timeout:
            self.logger.warn("SessionManager", "Transcript poll timeout, proceeding to full output")
            self.eventEmitter?.emit(.pollResultTimeout, .info, "Transcript poll timeout", ["phase": "transcript"])
        }

        // ── Phase 2: Poll for full output ──
        let fullPollResult = await self.transactionManager.pollResult(
            sessionId: sessionId, templateId: nil
        )
        guard !self.isDestroyed else { return }

        switch fullPollResult {
        case .success(let response):
            let outputResult = Self.mapToOutputResult(sessionId: sessionId, response)
            self.delegate?.scribe(EkaScribe.shared, didReadyOutput: sessionId, result: outputResult)
            self.eventEmitter?.emit(.outputReady, .success, "Output templates ready")

            // If not already COMPLETED (transcript failed/timed out), mark now
            if self.currentState != .completed {
                try? await self.dataManager.updateSessionState(sessionId, SessionState.completed.rawValue)
                self.transition(to: .completed)
            }

            let fullResult = Self.mapToSessionResult(sessionId: sessionId, response)
            self.delegate?.scribe(EkaScribe.shared, didCompleteSession: sessionId, result: fullResult)
            self.eventEmitter?.emit(.sessionCompleted, .success, "Session completed")

        case .failed(let error):
            self.eventEmitter?.emit(.pollResultFailed, .error, "Poll result failed: \(error)", ["error": error, "phase": "output"])
            if let readyTranscript {
                await self.completeWithAvailableOutput(sessionId: sessionId, transcript: readyTranscript)
            } else {
                self.handleError(sessionId: sessionId, code: .transcriptionFailed, message: error)
            }

        case .timeout:
            if let readyTranscript {
                self.logger.warn("SessionManager", "Full output poll timeout after transcript: \(sessionId)")
                self.eventEmitter?.emit(.pollResultTimeout, .info, "Output poll timeout after transcript", ["phase": "output"])
                await self.completeWithAvailableOutput(sessionId: sessionId, transcript: readyTranscript)
            } else {
                self.eventEmitter?.emit(.pollResultTimeout, .error, "Poll timeout", ["phase": "output"])
                self.handleError(
                    sessionId: sessionId,
                    code: .pollTimeout,
                    message: "Transcription is still processing. Please retry."
                )
            }
        }

        if let fullAudioResult {
            self.lastFullAudioPath = fullAudioResult.filePath
            Task { [weak self] in
                guard let self else { return }
                await self.uploadFullAudio(fullAudioResult)
            }
        }
    }

    private func queueForSync(sessionId: String, fullAudio: FullAudioResult?) async {
        logger.info("SessionManager", "queue for sync session=\(sessionId) recordedMs=\(recordedDurationMs) fullAudio=\(fullAudio != nil)")
        let seconds = recordedDurationMs / 1000
        await dataManager.updateOfflinePayload(sessionId) { payload in
            payload.awaitingSync = true
            payload.syncError = nil
            payload.fullAudioPath = fullAudio?.filePath
            payload.audioDurationSec = seconds > 0 ? seconds : nil
        }
        lastFullAudioPath = fullAudio?.filePath
        transition(to: .completed)
        eventEmitter?.emit(.sessionQueuedForSync, .info, "Session saved on device until the network is back")
        delegate?.scribe(EkaScribe.shared, didQueueSessionForSync: sessionId)
        EkaScribe.shared.syncPendingSessions()
    }

    private func watchForReconnect(sessionId: String, folderName: String) {
        guard let networkMonitor else { return }
        reconnectCancellable = networkMonitor.connectivity
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in
                self?.reconnect(sessionId: sessionId, folderName: folderName)
            }
    }

    private func reconnect(sessionId: String, folderName: String) {
        logger.info("SessionManager", "network back, reconnecting session=\(sessionId)")
        let sessionConfig: SessionConfig? = offlineLock.withLock {
            guard isOfflineSession, !isReconnecting, activeSessionId == sessionId,
                  [.recording, .paused].contains(currentState),
                  let config = activeSessionConfig else { return nil }
            isReconnecting = true
            return config
        }
        guard let sessionConfig else { return }

        reconnectTask = Task { [weak self] in
            guard let self else { return }
            let result = await transactionManager.initTransaction(sessionId: sessionId, sessionConfig: sessionConfig, folderName: folderName)
            switch result {
            case .success(_, let bid):
                let promoted: Bool = offlineLock.withLock {
                    isReconnecting = false
                    guard !Task.isCancelled, activeSessionId == sessionId else { return false }
                    isOfflineSession = false
                    return true
                }
                guard promoted else { return }
                reconnectCancellable = nil
                eventEmitter?.emit(.createSessionSuccess, .success, "Session created after the network came back", ["folderName": folderName, "bid": bid])
                pipeline?.resumeUploads(bid: bid)

            case .error(let message, .networkUnavailable):
                offlineLock.withLock { isReconnecting = false }
                logger.warn("SessionManager", "Create still failing on network: \(message)")

            case .error(let message, _):
                offlineLock.withLock { isReconnecting = false }
                reconnectCancellable = nil
                eventEmitter?.emit(.createSessionFailed, .error, "Create session failed: \(message)", ["error": message])
            }
        }
    }

    private func completeWithAvailableOutput(sessionId: String, transcript: SessionResult) async {
        logger.info("SessionManager", "completing with transcript only session=\(sessionId) templates=\(transcript.templates.count)")
        let result: SessionResult
        if case .success(let output) = await EkaScribe.shared.getSessionOutput(sessionId), !output.templates.isEmpty {
            result = output
        } else {
            result = transcript
        }
        delegate?.scribe(EkaScribe.shared, didCompleteSession: sessionId, result: result)
        eventEmitter?.emit(.sessionCompleted, .success, "Session completed with output still processing")
    }

    func cancel() {
        logger.info("SessionManager", "cancel requested session=\(activeSessionId ?? "nil") state=\(currentState.rawValue)")
        guard [.recording, .paused].contains(currentState) else { return }
        let sessionId = activeSessionId

        pipeline?.cancel()
        Task { await chunkUploader.clearCache() }

        if let sessionId {
            Task {
                try? await dataManager.updateUploadStage(sessionId, TransactionStage.cancelled.rawValue)
            }
        }

        eventEmitter?.emit(.sessionCancelled, .info, "Session cancelled")

        if let sessionId {
            delegate?.scribe(EkaScribe.shared, didCancelSession: sessionId)
        }

        cleanup()
        transition(to: .idle)
    }

    func destroy() {
        offlineLock.withLock { destroyed = true }
        delegate = nil
        eventEmitter = nil
        stopTask?.cancel()

        switch currentState {
        case .stopping, .processing:
            stopMonitor()
            flowCancellables.removeAll()
            reconnectCancellable = nil
            reconnectTask?.cancel()
        case .recording, .paused:
            keepRecording()
            cleanup()
            transition(to: .idle)
        default:
            cleanup()
            transition(to: .idle)
        }
    }

    private func keepRecording() {
        guard let pipeline, let sessionId = activeSessionId else { return }
        pauseClock()
        let recordedSec = recordedDurationMs / 1000
        let dataManager = dataManager
        self.pipeline = nil
        pipeline.pause()

        let backgroundTask = BackgroundTaskGuard(name: "EkaScribe.keepRecording", logger: logger)
        Task {
            let fullAudio = await pipeline.stop()
            await dataManager.updateOfflinePayload(sessionId) { payload in
                payload.fullAudioPath = fullAudio?.filePath
                payload.audioDurationSec = recordedSec > 0 ? recordedSec : nil
            }
            backgroundTask.end()
        }
    }

    private func transition(to newState: SessionState) {
        guard stateSubject.value.canTransition(to: newState) else {
            logger.warn("SessionManager", "Invalid transition: \(stateSubject.value.rawValue) -> \(newState.rawValue)")
            return
        }

        logger.info("SessionManager", "state \(stateSubject.value.rawValue) -> \(newState.rawValue) session=\(activeSessionId ?? "nil")")
        stateSubject.send(newState)

        if let sessionId = activeSessionId {
            Task {
                try? await dataManager.updateSessionState(sessionId, newState.rawValue)
            }
        }
    }

    private func cleanup() {
        offlineLock.withLock {
            isOfflineSession = false
            isReconnecting = false
        }
        reconnectCancellable = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        stopMonitor()
        flowCancellables.removeAll()
        pipeline?.cancel()
        pipeline = nil
        activeSessionId = nil
        activeSessionConfig = nil
        eventEmitter = nil
    }

    private func handleError(sessionId: String, code: ErrorCode, message: String) {
        logger.error("SessionManager", "session failed session=\(sessionId) code=\(code) message=\(message)")
        transition(to: .error)
        let error = ScribeError(code: code, message: message)
        delegate?.scribe(EkaScribe.shared, didFailWithError: error)
        delegate?.scribe(EkaScribe.shared, didFailSession: sessionId, error: error)
        eventEmitter?.emit(.sessionFailed, .error, message, ["errorCode": code.analyticsName, "error": message])
    }

    private func patchAudioDuration(sessionId: String) {
        let seconds = recordedDurationMs / 1000
        guard seconds > 0 else { return }
        var data: [String: ScribeJSONValue] = [:]
        for (key, value) in activeSessionConfig.flatMap({ TransactionManager.additionalData(for: $0) }) ?? [:] {
            data[key] = .string(value)
        }
        data["audio_duration"] = .number(Double(seconds))
        let payload = ScribeJSONValue.object(data)
        let emitter = eventEmitter
        Task {
            if case .failure(let error) = await EkaScribe.shared.patchSessionAdditionalData(sessionId, additionalData: payload) {
                self.logger.warn("SessionManager", "Audio duration patch failed: \(error)")
                emitter?.emit(.updateAudioDurationFailed, .error, "Update audio duration failed: \(error)", [
                    "durationSeconds": "\(seconds)",
                    "error": "\(error)"
                ])
            } else {
                emitter?.emit(.updateAudioDurationSuccess, .success, "Audio duration updated", ["durationSeconds": "\(seconds)"])
            }
        }
    }

    func confirmStillRecording() {
        awaitingAnswerSinceMs = nil
        nextPromptMs = recordedDurationMs + config.stillRecordingPromptSec * 1000
    }

    private func raise(_ alert: ScribeRecordingAlert) {
        logger.info("SessionManager", "recording alert \(alert.rawValue) session=\(activeSessionId ?? "nil")")
        guard let sessionId = activeSessionId else { return }
        eventEmitter?.emit(.recordingAlert, .info, "Recording alert: \(alert.rawValue)", ["alert": alert.rawValue])
        delegate?.scribe(EkaScribe.shared, didRaiseAlert: alert, sessionId: sessionId)
    }

    private func startClock() {
        accumulatedMs = 0
        segmentStartMs = timeProvider.nowMillis()
        nextPromptMs = config.stillRecordingPromptSec * 1000
        awaitingAnswerSinceMs = nil
        lowBatteryRaised = false
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                await self.checkLimits()
            }
        }
    }

    private func pauseClock() {
        if let segmentStartMs { accumulatedMs += timeProvider.nowMillis() - segmentStartMs }
        segmentStartMs = nil
    }

    private func resumeClock() {
        segmentStartMs = timeProvider.nowMillis()
        if awaitingAnswerSinceMs != nil { confirmStillRecording() }
    }

    private func stopMonitor() {
        pauseClock()
        monitorTask?.cancel()
        monitorTask = nil
    }

    private func checkLimits() async {
        let state = currentState
        guard state == .recording || state == .paused else { return }
        let recorded = recordedDurationMs
        if state == .recording {
            if recorded >= config.maxRecordingSec * 1000 {
                raise(.durationLimitReached)
                stop()
                return
            }
            if let since = awaitingAnswerSinceMs {
                if timeProvider.nowMillis() - since >= config.stillRecordingAnswerSec * 1000 {
                    awaitingAnswerSinceMs = nil
                    pause(reason: .noResponse)
                    raise(.pausedNoResponse)
                }
            } else if recorded >= nextPromptMs {
                awaitingAnswerSinceMs = timeProvider.nowMillis()
                raise(.stillRecording)
            }
        }
        if !lowBatteryRaised {
            let threshold = config.lowBatteryLevel
            let isLow = await MainActor.run { () -> Bool in
                let device = UIDevice.current
                device.isBatteryMonitoringEnabled = true
                return device.batteryState == .unplugged && device.batteryLevel >= 0 && device.batteryLevel <= threshold
            }
            if isLow {
                lowBatteryRaised = true
                raise(.lowBattery)
            }
        }
    }

    private func startFlowCollection() {
        flowCancellables.removeAll()

        pipeline?.voiceActivityFlow
            .sink { [weak self] data in
                self?.voiceActivitySubject.send(data)
            }
            .store(in: &flowCancellables)

        pipeline?.audioQualityFlow
            .sink { [weak self] data in
                self?.audioQualitySubject.send(data)
            }
            .store(in: &flowCancellables)

        pipeline?.audioFocusFlow
            .sink { [weak self] hasFocus in
                guard let self else { return }
                if !hasFocus, currentState == .recording {
                    pause(reason: .micInUse)
                    raise(.micInUse)
                } else if hasFocus, currentState == .paused, pausedForMic {
                    raise(.micAvailable)
                }
                eventEmitter?.emit(.audioFocusChanged, .info, hasFocus ? "Audio focus gained" : "Audio focus lost", ["hasFocus": "\(hasFocus)"])
                delegate?.scribe(EkaScribe.shared, didChangeAudioFocus: hasFocus)
            }
            .store(in: &flowCancellables)
    }

    func uploadFullAudio(_ result: FullAudioResult) async {
        logger.info("SessionManager", "upload full audio file=\(URL(fileURLWithPath: result.filePath).lastPathComponent)")
        let file = URL(fileURLWithPath: result.filePath)
        let format = EncodedChunk.AudioFormat.from(filePath: result.filePath)
        let metadata = UploadMetadata(
            chunkId: "\(result.sessionId)_full",
            sessionId: result.sessionId,
            chunkIndex: Int.max,
            fileName: "full_audio.\(format.fileExtension)_",
            folderName: result.folderName,
            bid: result.bid,
            mimeType: format.mimeType
        )

        switch await chunkUploader.upload(file: file, metadata: metadata) {
        case .success:
            eventEmitter?.emit(.fullAudioUploaded, .success, "Full audio uploaded")

        case .failure(let error, _):
            eventEmitter?.emit(.fullAudioUploadFailed, .error, "Full audio upload failed: \(error)")
        }
    }

    static func mapToSessionResult(sessionId: String, _ response: ScribeResultResponse) -> SessionResult {
        var templates: [TemplateOutput] = []
        let templateResults = response.data?.templateResults

        // Custom templates (e.g. SOAP, Clinical Notes, EMR, user-created templates)
        let customOutputs = templateResults?.custom?.compactMap { $0 }.filter { $0.documentType == "custom" || $0.documentType == "document" } ?? []
        for output in customOutputs {
            templates.append(
                TemplateOutput(
                    name: output.name,
                    title: output.name,
                    sections: parseSections(from: output.value),
                    sessionId: sessionId,
                    templateId: output.templateId,
                    documentId: output.documentId,
                    isEditable: true,
                    type: output.templateType ?? .json,
                    rawOutput: output.value
                )
            )
        }

        // Integration templates (e.g. eka_emr_template)
        let integrationOutputs = templateResults?.integration?.compactMap { $0 } ?? []
        for output in integrationOutputs {
            let templateType = TemplateType(rawValue: output.type ?? "") ?? .json
            templates.append(
                TemplateOutput(
                    name: output.name,
                    title: output.name,
                    sections: parseSections(from: output.value),
                    sessionId: sessionId,
                    templateId: output.templateId,
                    documentId: output.documentId,
                    isEditable: false,
                    type: templateType,
                    rawOutput: output.value
                )
            )
        }

        // Transcript
        let transcriptOutputs = templateResults?.transcript?.compactMap { $0 } ?? []
        for output in transcriptOutputs {
            let decoded = output.value.flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
            let section = SectionData(title: "Transcript", value: decoded ?? output.value)
            templates.append(
                TemplateOutput(
                    name: "Transcription",
                    title: "Transcription",
                    sections: [section],
                    sessionId: sessionId,
                    templateId: "transcript_template",
                    documentId: output.documentId,
                    isEditable: false,
                    type: .markdown,
                    rawOutput: output.value
                )
            )
        }

        let audioQuality = response.data?.audioMatrix?.quality
        return SessionResult(templates: templates, audioQuality: audioQuality)
    }

    /// Maps only the transcript templates from the response.
    static func mapToTranscriptResult(sessionId: String, _ response: ScribeResultResponse) -> SessionResult {
        var templates: [TemplateOutput] = []
        let transcriptOutputs = response.data?.templateResults?.transcript?.compactMap { $0 } ?? []
        for output in transcriptOutputs {
            let decoded = output.value.flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
            let section = SectionData(title: "Transcript", value: decoded ?? output.value)
            templates.append(
                TemplateOutput(
                    name: "Transcription",
                    title: "Transcription",
                    sections: [section],
                    sessionId: sessionId,
                    templateId: "transcript_template",
                    isEditable: false,
                    type: .markdown,
                    rawOutput: output.value
                )
            )
        }
        let audioQuality = response.data?.audioMatrix?.quality
        return SessionResult(templates: templates, audioQuality: audioQuality)
    }

    /// Maps only custom + integration templates (excludes transcript).
    static func mapToOutputResult(sessionId: String, _ response: ScribeResultResponse) -> SessionResult {
        var templates: [TemplateOutput] = []
        let templateResults = response.data?.templateResults

        let customOutputs = templateResults?.custom?.compactMap { $0 } ?? []
        for output in customOutputs {
            templates.append(
                TemplateOutput(
                    name: output.name,
                    title: output.name,
                    sections: parseSections(from: output.value),
                    sessionId: sessionId,
                    templateId: output.templateId,
                    isEditable: true,
                    type: output.templateType ?? .json,
                    rawOutput: output.value
                )
            )
        }

        let integrationOutputs = templateResults?.integration?.compactMap { $0 } ?? []
        for output in integrationOutputs {
            let templateType = TemplateType(rawValue: output.type ?? "") ?? .json
            templates.append(
                TemplateOutput(
                    name: output.name,
                    title: output.name,
                    sections: parseSections(from: output.value),
                    sessionId: sessionId,
                    templateId: output.templateId,
                    isEditable: true,
                    type: templateType,
                    rawOutput: output.value
                )
            )
        }

        let audioQuality = response.data?.audioMatrix?.quality
        return SessionResult(templates: templates, audioQuality: audioQuality)
    }

    /// Parse base64-encoded JSON [{title, value}] into SectionData array.
    /// Falls back to a single section if decoding fails.
    private static func parseSections(from base64Value: String?) -> [SectionData] {
        guard let base64Value,
              let data = Data(base64Encoded: base64Value),
              let decoded = String(data: data, encoding: .utf8),
              let jsonData = decoded.data(using: .utf8),
              let jsonArray = try? JSONSerialization.jsonObject(with: jsonData) as? [[String: String]]
        else {
            // Fallback: try as plain base64 text
            if let base64Value,
               let data = Data(base64Encoded: base64Value),
               let text = String(data: data, encoding: .utf8) {
                return [SectionData(title: nil, value: text)]
            }
            return []
        }

        return jsonArray.map { item in
            SectionData(title: item["title"], value: item["value"])
        }
    }
}
