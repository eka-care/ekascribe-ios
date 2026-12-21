import Foundation

final class TransactionManager: TransactionManaging {
    private let apiService: ScribeAPIServiceProtocol
    private let dataManager: DataManager
    private let chunkUploader: ChunkUploader
    private let bucketName: String
    private let maxUploadRetries: Int
    private let pollMaxRetries: Int
    private let pollDelayMs: Int
    private let networkMonitor: NetworkMonitoring
    private let logger: Logger

    init(
        apiService: ScribeAPIServiceProtocol,
        dataManager: DataManager,
        chunkUploader: ChunkUploader,
        bucketName: String,
        maxUploadRetries: Int,
        pollMaxRetries: Int,
        pollDelayMs: Int,
        networkMonitor: NetworkMonitoring,
        logger: Logger
    ) {
        self.apiService = apiService
        self.dataManager = dataManager
        self.chunkUploader = chunkUploader
        self.bucketName = bucketName
        self.maxUploadRetries = maxUploadRetries
        self.pollMaxRetries = pollMaxRetries
        self.pollDelayMs = pollDelayMs
        self.networkMonitor = networkMonitor
        self.logger = logger
    }

    func initTransaction(sessionId: String, sessionConfig: SessionConfig, folderName: String) async -> TransactionResult {
        logger.info("Txn", "create session=\(sessionId) templates=\(sessionConfig.outputTemplates?.compactMap(\.templateId) ?? []) model=\(sessionConfig.modelType) folder=\(folderName)")
        let appointmentId = sessionConfig.patientDetails?.visitId.flatMap { $0.isEmpty ? nil : $0 }
        let request = CreateSessionRequest(
            sessionId: sessionId,
            templates: sessionConfig.outputTemplates?.compactMap(\.templateId) ?? [],
            model: sessionConfig.modelType,
            languageHint: sessionConfig.languages,
            transcriptLanguage: sessionConfig.transcriptLanguage,
            sessionMode: sessionConfig.mode,
            patientDetails: sessionConfig.patientDetails.map {
                CreateSessionPatientDTO(
                    oid: $0.patientId,
                    name: $0.name,
                    age: $0.age.map(String.init),
                    gender: $0.biologicalSex
                )
            },
            additionalData: Self.additionalData(for: sessionConfig),
            source: appointmentId == nil ? "scribe" : "emr",
            sourceId: appointmentId ?? sessionId
        )

        switch await apiService.createSession(request) {
        case .success(let response, _):
            if let returnedId = response.sessionId, !returnedId.isEmpty, returnedId != sessionId {
                return .error(message: "The server created a different session (\(returnedId))", code: .initTransactionFailed)
            }
            let bid = response.bid ?? ""
            try? await dataManager.updateStageAndBid(sessionId, TransactionStage.stop.rawValue, bid)
            return .success(folderName: folderName, bid: bid)

        case .serverError(401, let message, _):
            return .error(message: message, code: .authenticationRequired)

        case .serverError(409, _, _):
            let bid = (try? await dataManager.getSession(sessionId))?.bid ?? ""
            try? await dataManager.updateStageAndBid(sessionId, TransactionStage.stop.rawValue, bid)
            return .success(folderName: folderName, bid: bid)

        case .serverError(_, let message, let errorCode):
            let mappedCode: ErrorCode? = (errorCode == "txn_limit_exceeded") ? .txnLimitReached : nil
            return .error(message: message, code: mappedCode)

        case .networkError(let error):
            return .error(message: "Network error: \(error.localizedDescription)", code: .networkUnavailable)

        case .unknownError(let error):
            return .error(message: "Unknown error: \(error.localizedDescription)")
        }
    }

    func stopTransaction(sessionId: String) async -> TransactionResult {
        logger.info("Txn", "end session=\(sessionId)")
        let allChunks = (try? await dataManager.getAllChunks(sessionId: sessionId)) ?? []
        let uploaded = allChunks.filter { $0.uploadState == UploadState.success.rawValue }.count
        let request = EndSessionRequest(audioFilesSent: allChunks.count, audioFilesUploaded: uploaded)

        switch await apiService.endSession(sessionId, request) {
        case .success:
            try? await dataManager.updateUploadStage(sessionId, TransactionStage.analyzing.rawValue)
            return .success()

        case .serverError(401, let message, _):
            return .error(message: message, code: .authenticationRequired)

        case .serverError(400, let message, let errorCode) where Self.isAlreadyEnded(message: message, errorCode: errorCode):
            try? await dataManager.updateUploadStage(sessionId, TransactionStage.analyzing.rawValue)
            return .success()

        case .serverError(_, let message, _):
            return .error(message: message)

        case .networkError(let error):
            return .error(message: "Network error: \(error.localizedDescription)", code: .networkUnavailable)

        case .unknownError(let error):
            return .error(message: "Unknown error: \(error.localizedDescription)")
        }
    }

    static func isAlreadyEnded(message: String, errorCode: String?) -> Bool {
        let text = [message, errorCode ?? ""].joined(separator: " ").lowercased()
        return text.contains("already ended") || text.contains("already_ended")
    }

    func commitTransaction(sessionId: String) async -> TransactionResult {
        logger.info("Txn", "commit session=\(sessionId)")
        if let session = try? await dataManager.getSession(sessionId),
           session.uploadStage != TransactionStage.commit.rawValue {
            return .success()
        }
        let chunks = try? await dataManager.getUploadedChunks(sessionId: sessionId)
        let audioFiles = chunks?.map { $0.fileName } ?? []
        let request = StopTransactionRequest(audioFiles: audioFiles, chunkInfo: [])

        switch await apiService.commitTransaction(sessionId, request) {
        case .success:
            try? await dataManager.updateUploadStage(sessionId, TransactionStage.analyzing.rawValue)
            return .success()

        case .serverError(401, let message, _):
            return .error(message: message, code: .authenticationRequired)

        case .serverError(_, let message, _):
            return .error(message: message)

        case .networkError(let error):
            return .error(message: "Network error: \(error.localizedDescription)", code: .networkUnavailable)

        case .unknownError(let error):
            return .error(message: "Unknown error: \(error.localizedDescription)")
        }
    }

    static func additionalData(for sessionConfig: SessionConfig) -> [String: String]? {
        var data = sessionConfig.additionalData ?? [:]
        if let visitId = sessionConfig.patientDetails?.visitId, !visitId.isEmpty, data["visit_id"] == nil {
            data["visit_id"] = visitId
        }
        if let section = sessionConfig.section, !section.isEmpty { data["section"] = section }
        if let speciality = sessionConfig.speciality, !speciality.isEmpty { data["speciality"] = speciality }
        return data.isEmpty ? nil : data
    }

    func pollResult(sessionId: String, templateId: String? = nil) async -> TransactionPollResult {
        let successStates: Set<ResultStatus> = [.success, .partialCompleted]
        let failureStates: Set<ResultStatus> = [.failure]

        for _ in 0..<pollMaxRetries {
            switch await apiService.getTransactionResult(sessionId, templateId: templateId) {
            case .success(let response, let statusCode):
                if statusCode == 202 {
                    logger.debug("Txn", "poll session=\(sessionId) template=\(templateId ?? "all") still processing")
                    try? await Task.sleep(nanoseconds: UInt64(pollDelayMs) * 1_000_000)
                    continue
                }

                let templateResults = response.data?.templateResults
                let statuses: [ResultStatus] = (templateResults?.transcript?.compactMap { $0?.status } ?? [])
                    + (templateResults?.custom?.compactMap { $0?.status } ?? [])
                    + (templateResults?.integration?.compactMap { $0?.status } ?? [])

                logger.debug("Txn", "poll session=\(sessionId) template=\(templateId ?? "all") http=\(statusCode) statuses=\(statuses)")
                if statuses.contains(where: { successStates.contains($0) }) {
                    try? await dataManager.updateUploadStage(sessionId, TransactionStage.completed.rawValue)
                    return .success(result: response)
                }

                if response.hasFailed || (!statuses.isEmpty && statuses.allSatisfy({ failureStates.contains($0) })) {
                    let message = response.firstErrorMessage ?? "Notes couldn't be generated for this recording."
                    logger.warn("Txn", "poll session=\(sessionId) failed on server status=\(response.sessionStatus ?? "nil") message=\(message)")
                    try? await dataManager.updateUploadStage(sessionId, TransactionStage.failure.rawValue)
                    return .failed(error: message)
                }

                try? await Task.sleep(nanoseconds: UInt64(pollDelayMs) * 1_000_000)

            case .serverError(410, let message, _):
                try? await dataManager.updateUploadStage(sessionId, TransactionStage.failure.rawValue)
                return .failed(error: message.isEmpty ? "The session expired" : message)

            case .serverError(_, let message, _):
                logger.warn("Txn", "Poll server error: \(message)")
                try? await Task.sleep(nanoseconds: UInt64(pollDelayMs) * 1_000_000)

            case .networkError(let error):
                logger.warn("Txn", "Poll network error", error)
                try? await Task.sleep(nanoseconds: UInt64(pollDelayMs) * 1_000_000)

            case .unknownError(let error):
                logger.warn("Txn", "Poll unknown error", error)
                try? await Task.sleep(nanoseconds: UInt64(pollDelayMs) * 1_000_000)
            }
        }

        return .timeout
    }

    func retryFailedUploads(sessionId: String, onChunkEvent: ((SessionEventName, EventType, String, [String: String]) -> Void)? = nil) async -> Bool {
        logger.info("Txn", "retry failed uploads session=\(sessionId)")
        await chunkUploader.clearCache()

        guard networkMonitor.isConnected else {
            logger.warn("Txn", "Network unavailable — skipping upload retry for session \(sessionId)")
            return false
        }

        guard let allChunks = try? await dataManager.getAllChunks(sessionId: sessionId) else {
            return false
        }

        let toRetry = allChunks.filter { $0.uploadState != UploadState.success.rawValue }
        guard !toRetry.isEmpty else {
            return (try? await dataManager.areAllChunksUploaded(sessionId: sessionId)) ?? false
        }

        guard let session = try? await dataManager.getSession(sessionId) else {
            return false
        }

        let folderName = session.folderName ?? ""
        let bid = session.bid ?? ""

        // Parallel retry sweep, capped at PipelineLimits.maxConcurrentUploads.
        // Each chunk's success/failure is handled independently; aggregate
        // success is computed at the end via areAllChunksUploaded.
        await withTaskGroup(of: Void.self) { group in
            var launched = 0
            var iterator = toRetry.makeIterator()
            let cap = PipelineLimits.maxConcurrentUploads

            // Prime the pool.
            while launched < cap, let chunk = iterator.next() {
                group.addTask { [self] in
                    await retryOne(chunk, folderName: folderName, bid: bid, onChunkEvent: onChunkEvent)
                }
                launched += 1
            }

            // As each task finishes, feed the next one in. Cap of `cap` concurrent uploads.
            while await group.next() != nil {
                if let chunk = iterator.next() {
                    group.addTask { [self] in
                        await retryOne(chunk, folderName: folderName, bid: bid, onChunkEvent: onChunkEvent)
                    }
                }
            }
        }

        return (try? await dataManager.areAllChunksUploaded(sessionId: sessionId)) ?? false
    }

    private func retryOne(
        _ chunk: AudioChunkRecord,
        folderName: String,
        bid: String,
        onChunkEvent: ((SessionEventName, EventType, String, [String: String]) -> Void)?
    ) async {
        let file = URL(fileURLWithPath: chunk.filePath)
        guard FileManager.default.fileExists(atPath: chunk.filePath) else {
            logger.warn("Txn", "Chunk file missing for retry: \(chunk.filePath)")
            return
        }

        onChunkEvent?(.chunkRetryStarted, .info, "Retrying chunk upload", [
            "chunkId": chunk.chunkId,
            "chunkIndex": "\(chunk.chunkIndex)"
        ])

        try? await dataManager.markInProgress(chunk.chunkId)

        let metadata = UploadMetadata(
            chunkId: chunk.chunkId,
            sessionId: chunk.sessionId,
            chunkIndex: chunk.chunkIndex,
            fileName: chunk.fileName,
            folderName: folderName,
            bid: bid
        )

        switch await chunkUploader.upload(file: file, metadata: metadata) {
        case .success:
            try? await dataManager.markUploaded(chunk.chunkId)
            deleteFile(file, logger: logger)
            onChunkEvent?(.chunkRetrySuccess, .success, "Chunk retry upload succeeded", [
                "chunkId": chunk.chunkId,
                "chunkIndex": "\(chunk.chunkIndex)"
            ])

        case .failure(let error, _):
            try? await dataManager.markFailed(chunk.chunkId)
            onChunkEvent?(.chunkRetryFailed, .error, "Chunk retry upload failed: \(error)", [
                "chunkId": chunk.chunkId,
                "chunkIndex": "\(chunk.chunkIndex)",
                "error": error
            ])
        }
    }

    func checkAndProgress(sessionId: String, sessionConfig: SessionConfig? = nil, force: Bool = false) async -> TransactionResult {
        logger.info("Txn", "check and progress session=\(sessionId) force=\(force) hasConfig=\(sessionConfig != nil)")
        guard let session = try? await dataManager.getSession(sessionId) else {
            return .error(message: "Session not found")
        }

        guard let stage = TransactionStage(rawValue: session.uploadStage) else {
            return .error(message: "Unknown stage")
        }

        switch stage {
        case .initialize:
            guard let sessionConfig = sessionConfig ?? OfflineSessionPayload.decode(session.metadata)?.sessionConfig else {
                return .error(message: "No session config for recovery")
            }
            let folderName = session.folderName ?? Self.defaultFolderName()
            let result = await initTransaction(sessionId: sessionId, sessionConfig: sessionConfig, folderName: folderName)
            if case .success = result {
                return await checkAndProgress(sessionId: sessionId, sessionConfig: sessionConfig, force: force)
            }
            return result

        case .stop:
            let allUploaded = await retryFailedUploads(sessionId: sessionId, onChunkEvent: nil)
            if !allUploaded && !force {
                return .error(message: "Not all chunks uploaded. Use forceCommit=true.")
            }
            let result = await stopTransaction(sessionId: sessionId)
            if case .success = result {
                return await checkAndProgress(sessionId: sessionId, sessionConfig: sessionConfig, force: force)
            }
            return result

        case .commit:
            let result = await commitTransaction(sessionId: sessionId)
            if case .success = result {
                return await checkAndProgress(sessionId: sessionId, sessionConfig: sessionConfig, force: force)
            }
            return result

        case .analyzing:
            switch await pollResult(sessionId: sessionId, templateId: nil) {
            case .success:
                try? await dataManager.updateSessionState(sessionId, SessionState.completed.rawValue)
                return .success()
            case .failed(let error):
                return .error(message: error)
            case .timeout:
                return .error(message: "Poll timeout")
            }

        case .completed, .failure, .error, .cancelled:
            return .success()
        }
    }

    var isConnected: Bool { networkMonitor.isConnected }

    static func defaultFolderName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyMMdd"
        return formatter.string(from: Date())
    }
}
