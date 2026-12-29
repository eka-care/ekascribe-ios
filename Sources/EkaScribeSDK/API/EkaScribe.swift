import Combine
import Foundation

public final class EkaScribe: @unchecked Sendable {
    public static let shared = EkaScribe()

    private init() {}

    private var sessionManager: SessionManager?
    private var transactionManager: TransactionManager?
    private var dataManager: DataManager?
    private var networkClient: ScribeNetworkClient?
    private var apiService: ScribeAPIServiceProtocol?
    var documentService: ScribeDocumentServiceProtocol?
    private var modelDownloader: ModelDownloader?
    private var networkMonitor: NetworkMonitor?
    private var outputDir: URL?
    private var offlineSync: OfflineSessionSync?
    private var isInitialized = false
    private var config: EkaScribeConfig?
    private var cancellables: Set<AnyCancellable> = []
    internal private(set) var logger: Logger = NoOpLogger()

    @Published public private(set) var analyserState: AnalyserState = .idle

    public var prepareSyncedSession: (@Sendable (String) async -> Void)?

    public func initialize(config: EkaScribeConfig, delegate: EkaScribeDelegate) throws {
        let consoleLogger: Logger = config.debugMode ? DefaultLogger() : NoOpLogger()
        let forwardingLogger = config.logHandler.map { ForwardingLogger(base: consoleLogger, handler: $0) }
        let logger: Logger = forwardingLogger ?? consoleLogger
        self.logger = logger
        let timeProvider = DefaultTimeProvider()

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let filesDir = appSupport.appendingPathComponent("EkaScribeSDK")
        try? FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)

        let dbPath = filesDir.appendingPathComponent("eka_scribe.sqlite").path
        let database: ScribeDatabase
        do {
            database = try ScribeDatabase(path: dbPath)
        } catch {
            throw error
        }

        let dataManager = DefaultDataManager(database: database, timeProvider: timeProvider, logger: logger)

        let networkClient = ScribeNetworkClient(
            baseURL: config.baseURL,
            clientInfo: config.clientInfo,
            tokenStorage: config.tokenStorage,
            refreshTokenPath: config.refreshTokenPath,
            logger: logger
        )
        let apiService = ScribeAPIService(networkClient: networkClient, logger: logger)

        let networkMonitor = NetworkMonitor()

        let credentialProvider = S3CredentialProvider(
            credentialsURL: config.credentialsURL,
            networkClient: networkClient,
            logger: logger
        )
        let chunkUploader = S3ChunkUploader(
            credentialProvider: credentialProvider,
            bucketName: config.bucketName,
            maxRetryCount: config.maxUploadRetries,
            networkMonitor: networkMonitor,
            logger: logger
        )

        let encoder = M4aAudioEncoder(logger: logger)

        let downloader = ModelDownloader(filesDir: filesDir, logger: logger)

        let outputDir = filesDir.appendingPathComponent("output")
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        self.outputDir = outputDir

        let pipelineFactory = Pipeline.Factory(
            config: config,
            dataManager: dataManager,
            encoder: encoder,
            chunkUploader: chunkUploader,
            modelDownloader: downloader,
            outputDir: outputDir,
            timeProvider: timeProvider,
            logger: logger
        )

        let transactionManager = TransactionManager(
            apiService: apiService,
            dataManager: dataManager,
            chunkUploader: chunkUploader,
            bucketName: config.bucketName,
            maxUploadRetries: config.maxUploadRetries,
            pollMaxRetries: config.pollMaxRetries,
            pollDelayMs: config.pollDelayMs,
            networkMonitor: networkMonitor,
            logger: logger
        )

        let sessionManager = SessionManager(
            config: config,
            dataManager: dataManager,
            pipelineFactory: pipelineFactory,
            transactionManager: transactionManager,
            chunkUploader: chunkUploader,
            timeProvider: timeProvider,
            logger: logger,
            networkMonitor: networkMonitor
        )
        sessionManager.setDelegate(delegate)
        forwardingLogger?.activeSessionId = { [weak sessionManager] in sessionManager?.activeId }

        let offlineSync = OfflineSessionSync(
            dataManager: dataManager,
            transactionManager: transactionManager,
            chunkUploader: chunkUploader,
            networkMonitor: networkMonitor,
            logger: logger,
            delegate: delegate,
            activeSessionId: { [weak sessionManager] in sessionManager?.activeId },
            currentOwnerId: { config.tokenStorage.currentOwnerId() }
        )

        self.config = config
        self.networkMonitor = networkMonitor
        self.sessionManager = sessionManager
        self.transactionManager = transactionManager
        self.dataManager = dataManager
        self.networkClient = networkClient
        self.apiService = apiService
        self.documentService = ScribeDocumentService(networkClient: networkClient)
        self.modelDownloader = downloader
        self.offlineSync = offlineSync
        self.isInitialized = true
        offlineSync.start()

        downloader.$state
            .sink { [weak self] state in
                guard let self else { return }
                analyserState = state
            }
            .store(in: &cancellables)

        if config.enableAnalyser {
            Task { await downloader.downloadIfNeeded() }
        } else {
            analyserState = .disabled
        }
    }

    public func startSession(
        config: SessionConfig,
        onStart: @escaping (String) -> Void = { _ in },
        onError: @escaping (ScribeError) -> Void = { _ in }
    ) async throws {
        let manager = try requireInitialized()
        await manager.start(sessionConfig: config, onStart: onStart, onError: onError)
    }

    public func pauseSession() {
        sessionManager?.pause()
    }

    public func resumeSession() {
        sessionManager?.resume()
    }

    public func stopSession() {
        sessionManager?.stop()
    }

    public func cancelSession() {
        sessionManager?.cancel()
    }

    public func isRecording() -> Bool {
        sessionManager?.currentState == .recording
    }

    public var recordedDurationMs: Int {
        sessionManager?.recordedDurationMs ?? 0
    }

    public func confirmStillRecording() {
        sessionManager?.confirmStillRecording()
    }

    public func getUnfinishedSessions(within interval: TimeInterval = 24 * 60 * 60) async -> [ScribeUnfinishedSession] {
        guard let dataManager = try? requireDM(), let records = try? await dataManager.getAllSessions() else { return [] }
        let activeId = sessionManager?.activeId
        let owner = config?.tokenStorage.currentOwnerId()
        let cutoff = Int((Date().timeIntervalSince1970 - interval) * 1000)
        let unfinishedStates: Set<String> = [SessionState.recording.rawValue, SessionState.paused.rawValue, SessionState.stopping.rawValue]
        let recoverableStages: Set<String> = [TransactionStage.initialize.rawValue, TransactionStage.stop.rawValue]
        var result: [ScribeUnfinishedSession] = []
        for record in records where record.sessionId != activeId
            && record.belongs(to: owner)
            && record.createdAt >= cutoff
            && unfinishedStates.contains(record.state)
            && recoverableStages.contains(record.uploadStage)
            && OfflineSessionPayload.decode(record.metadata).map({ $0.awaitingSync || $0.stopInFlight == true }) != true {
            let chunks = (try? await dataManager.getAllChunks(sessionId: record.sessionId)) ?? []
            guard !chunks.isEmpty else { continue }
            let patient = SessionPatientMetadata.decode(record.sessionMetadata)
            result.append(ScribeUnfinishedSession(
                sessionId: record.sessionId,
                createdAt: Date(timeIntervalSince1970: TimeInterval(record.createdAt) / 1000),
                recordedMs: chunks.reduce(0) { $0 + $1.durationMs },
                patientName: patient?.name,
                patientId: patient?.patientId,
                visitId: patient?.visitId
            ))
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    public func recoverSession(_ sessionId: String) async -> Result<SessionResult, Error> {
        do {
            let dataManager = try requireDM()
            let transactionManager = try requireTxnManager()
            if networkMonitor?.isConnected == false {
                await queueForSync(sessionId)
                return .failure(ScribeError(code: .networkUnavailable, message: "Saved on this device until the network is back"))
            }
            try? await dataManager.updateSessionState(sessionId, SessionState.processing.rawValue)
            let progress = await transactionManager.checkAndProgress(sessionId: sessionId, force: true)
            if case .error(let message, .authenticationRequired) = progress {
                await queueForSync(sessionId)
                return .failure(ScribeError(code: .authenticationRequired, message: message))
            }
            if case .error(let message, let code) = progress {
                try? await dataManager.updateSessionState(sessionId, SessionState.error.rawValue)
                return .failure(ScribeException(code: code ?? .unknown, message: message))
            }
            return await getSessionOutput(sessionId)
        } catch {
            return .failure(error)
        }
    }

    public func getPendingSyncSessions() async -> [ScribePendingSession] {
        guard let offlineSync, let dataManager = try? requireDM() else { return [] }
        let syncingId = offlineSync.currentSyncingId
        var result: [ScribePendingSession] = []
        for (record, payload) in await offlineSync.pendingRecords() {
            let chunks = (try? await dataManager.getAllChunks(sessionId: record.sessionId)) ?? []
            let patient = payload.patient
            result.append(ScribePendingSession(
                sessionId: record.sessionId,
                createdAt: Date(timeIntervalSince1970: TimeInterval(record.createdAt) / 1000),
                recordedMs: payload.audioDurationSec.map { $0 * 1000 } ?? chunks.reduce(0) { $0 + $1.durationMs },
                patientName: patient?.name,
                patientId: patient?.patientId,
                visitId: patient?.visitId,
                isSyncing: record.sessionId == syncingId,
                failureMessage: payload.syncError
            ))
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    public func syncPendingSessions() {
        offlineSync?.syncPending()
    }

    public func syncPendingSessionsAndWait() async {
        await offlineSync?.syncPendingAndWait()
    }

    public func hasPendingSync() async -> Bool {
        await offlineSync?.hasPendingSync() ?? false
    }

    public func retrySync(_ sessionId: String) async {
        guard let dataManager = try? requireDM() else { return }
        await dataManager.updateOfflinePayload(sessionId) { payload in
            payload.awaitingSync = true
            payload.syncError = nil
        }
        offlineSync?.syncPending()
    }

    private func queueForSync(_ sessionId: String) async {
        guard let dataManager = try? requireDM() else { return }
        await dataManager.updateOfflinePayload(sessionId) { payload in
            payload.awaitingSync = true
            payload.syncError = nil
        }
        try? await dataManager.updateSessionState(sessionId, SessionState.completed.rawValue)
    }

    public func discardUnfinishedSession(_ sessionId: String) async {
        guard let dataManager = try? requireDM() else { return }
        let payload = await dataManager.offlinePayload(sessionId)
        let neverReachedServer = (try? await dataManager.getSession(sessionId))?.uploadStage == TransactionStage.initialize.rawValue
        try? await dataManager.updateUploadStage(sessionId, TransactionStage.cancelled.rawValue)
        try? await dataManager.updateSessionState(sessionId, SessionState.idle.rawValue)
        await dataManager.updateOfflinePayload(sessionId) { payload in
            payload.awaitingSync = false
            payload.syncError = nil
        }
        for chunk in (try? await dataManager.getAllChunks(sessionId: sessionId)) ?? [] {
            try? FileManager.default.removeItem(atPath: chunk.filePath)
        }
        if let path = payload?.fullAudioPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        if !neverReachedServer {
            _ = await deleteSession(sessionId)
        }
        try? await dataManager.deleteSession(sessionId)
    }

    public func getSessionState() throws -> AnyPublisher<SessionState, Never> {
        let manager = try requireInitialized()
        return manager.stateFlow
    }

    public func getAudioQuality() throws -> AnyPublisher<AudioQualityMetrics, Never> {
        let manager = try requireInitialized()
        return manager.audioQualityFlow
    }

    public func getVoiceActivity() throws -> AnyPublisher<VoiceActivityData, Never> {
        let manager = try requireInitialized()
        return manager.voiceActivityFlow
    }

    public func getUploadProgress(sessionId: String) throws -> AnyPublisher<UploadStage?, Never> {
        let dataManager = try requireDM()
        return dataManager.observeSession(sessionId)
            .map { record in
                guard let stage = record?.uploadStage else { return nil }
                return UploadStage(rawValue: stage)
            }
            .eraseToAnyPublisher()
    }

    public func getSessions() async throws -> [ScribeSession] {
        let dataManager = try requireDM()
        let sessions = try await dataManager.getAllSessions()
        let owner = config?.tokenStorage.currentOwnerId()
        return sessions.filter { $0.belongs(to: owner) }.compactMap(Self.mapSession)
    }

    public func getSession(_ sessionId: String) async throws -> ScribeSession? {
        let dataManager = try requireDM()
        let session = try await dataManager.getSession(sessionId)
        return session.flatMap(Self.mapSession)
    }

    public func retrySession(_ sessionId: String, forceCommit: Bool = false) async throws -> TransactionResult {
        let transactionManager = try requireTxnManager()
        let result = await transactionManager.checkAndProgress(sessionId: sessionId, force: forceCommit)
        if case .error(_, .authenticationRequired) = result {
            await queueForSync(sessionId)
        }
        return result
    }

    public func getSessionOutput(_ sessionId: String) async -> Result<SessionResult, Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }

        logger.debug("Result", "getSessionOutput start session=\(sessionId)")
        switch await api.getSessionResult(sessionId) {
        case .success(let response, _):
            let result = SessionManager.mapToSessionResult(sessionId: sessionId, response)
            logger.debug("Result", "getSessionOutput done session=\(sessionId) templates=\(result.templates.map { "\($0.templateId ?? "nil"):\(($0.rawOutput ?? "").isEmpty ? "empty" : "content")" })")
            return .success(result)
        case .serverError(_, let message, _):
            return .failure(ScribeException(code: .transcriptionFailed, message: message))
        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    public func pollSessionResult(_ sessionId: String) async -> Result<SessionResult, Error> {
        do {
            _ = try requireAPI()
        } catch {
            return .failure(error)
        }

        guard let config else {
            return .failure(ScribeException(code: .invalidConfig, message: "SDK config unavailable"))
        }

        for _ in 0..<config.pollMaxRetries {
            let result = await getSessionOutput(sessionId)
            switch result {
            case .success(let sessionResult):
                return .success(sessionResult)
            case .failure:
                try? await Task.sleep(nanoseconds: UInt64(config.pollDelayMs) * 1_000_000)
            }
        }

        return .failure(ScribeException(code: .pollTimeout, message: "Result polling timed out"))
    }

    public func convertTransactionResult(_ sessionId: String, templateId: String) async -> Result<Bool, Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }

        logger.debug("Result", "processTemplate start session=\(sessionId) template=\(templateId)")
        switch await api.convertTransactionResult(sessionId, templateId: templateId) {
        case .success(_, let statusCode):
            logger.debug("Result", "processTemplate accepted session=\(sessionId) template=\(templateId) status=\(statusCode)")
            return .success(true)
        case .serverError(let statusCode, let message, _):
            logger.warn("Result", "processTemplate failed session=\(sessionId) template=\(templateId) status=\(statusCode) message=\(message)", nil)
            return .failure(ScribeException(code: .unknown, message: message))
        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    public func updateSessionResult(_ sessionId: String, updatedData: [SessionData]) async -> Result<Bool, Error> {
        for item in updatedData {
            let body = Data(item.data.utf8)
            logger.debug("Result", "updateSessionResult session=\(sessionId) template=\(item.templateId) document=\(item.documentId) bytes=\(body.count)")
            if case .failure(let error) = await uploadDocumentBody(sessionId: sessionId, documentId: item.documentId, body: body) {
                logger.warn("Result", "updateSessionResult failed session=\(sessionId) document=\(item.documentId)", error)
                return .failure(error)
            }
        }
        logger.debug("Result", "updateSessionResult saved session=\(sessionId) documents=\(updatedData.count)")
        return .success(true)
    }

    public func getTemplates() async -> Result<[TemplateItem], Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }

        switch await api.getTemplates() {
        case .success(let response, _):
            let items = response.items?.compactMap { dto -> TemplateItem? in
                guard let id = dto.id, let title = dto.title else { return nil }
                return TemplateItem(
                    isDefault: dto.isDefault ?? false,
                    desc: dto.desc,
                    id: id,
                    isFavorite: dto.isFavorite ?? false,
                    sectionIds: dto.sectionIds ?? [],
                    title: title
                )
            } ?? []
            return .success(items)

        case .serverError(_, let message, _):
            return .failure(ScribeException(code: .unknown, message: message))

        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    public func updateTemplates(favouriteTemplates: [String]) async -> Result<Void, Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }

        let request = UpdateTemplatesRequest(data: .init(myTemplates: favouriteTemplates))
        switch await api.updateTemplates(request) {
        case .success:
            return .success(())
        case .serverError(_, let message, _):
            return .failure(ScribeException(code: .unknown, message: message))
        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    public func getUserConfigs() async -> Result<UserConfigs, Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }

        switch await api.getUserConfig() {
        case .success(let response, _):
            guard let config = mapUserConfigs(response) else {
                return .failure(ScribeException(code: .unknown, message: "Invalid user config payload"))
            }
            return .success(config)

        case .serverError(_, let message, _):
            return .failure(ScribeException(code: .unknown, message: message))

        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    public func updateUserConfigs(_ prefs: SelectedUserPreferences) async -> Result<Bool, Error> {
        let api: ScribeAPIServiceProtocol
        do {
            api = try requireAPI()
        } catch {
            return .failure(error)
        }

        let request = UpdateUserConfigRequest(
            data: .init(
                consultationMode: prefs.consultationMode?.id,
                inputLanguages: prefs.languages.map { .init(id: $0.id, name: $0.name) },
                modelType: prefs.modelType?.id,
                outputFormatTemplate: prefs.outputTemplates.map { .init(id: $0.id, name: $0.name, templateType: nil) }
            )
        )

        switch await api.updateUserConfig(request) {
        case .success:
            return .success(true)
        case .serverError(_, let message, _):
            return .failure(ScribeException(code: .unknown, message: message))
        case .networkError(let error), .unknownError(let error):
            return .failure(error)
        }
    }

    public func getHistory(count: Int? = nil, oid: String? = nil) async throws -> [ScribeHistoryItem] {
        let apiService = try requireAPI()
        logger.debug("History", "getHistory start count=\(count.map(String.init) ?? "nil") oid=\(oid ?? "nil")")
        switch await apiService.getHistory(count: count, oid: oid) {
        case .success(let response, _):
            logger.debug("History", "getHistory done items=\(response.data?.count ?? 0) statuses=\(response.data?.map { "\($0.txnId ?? "nil"):\($0.processingStatus ?? "nil")" } ?? [])")
            return response.data?.map { item in
                ScribeHistoryItem(
                    bId: item.bId,
                    createdAt: item.createdAt,
                    flavour: item.flavour,
                    mode: item.mode,
                    oid: item.oid,
                    processingStatus: item.processingStatus,
                    txnId: item.txnId,
                    userStatus: item.userStatus,
                    uuid: item.uuid,
                    version: item.version,
                    patientDetails: item.patientDetails.map {
                        ScribePatientInfo(
                            age: $0.age.flatMap { Int($0) },
                            biologicalSex: $0.biologicalSex,
                            name: $0.name,
                            patientId: $0.patientId,
                            visitId: $0.visitId
                        )
                    }
                )
            } ?? []

        case .serverError(404, _, _):
            logger.debug("History", "getHistory 404, no sessions")
            return []

        case .serverError(_, let message, _):
            throw ScribeException(code: .unknown, message: message)

        case .networkError(let error), .unknownError(let error):
            throw error
        }
    }

    public func getFullAudioFile() -> URL? {
        guard let path = sessionManager?.lastFullAudioPath,
              FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    /// The recording of any session made on this device, while its file is still here.
    public func getFullAudioFile(sessionId: String) -> URL? {
        guard let outputDir else { return nil }
        return ["\(sessionId)_full_audio.m4a_", "\(sessionId)_full_audio.m4a"]
            .map { outputDir.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func destroy() {
        sessionManager?.destroy()
        sessionManager = nil
        transactionManager = nil
        dataManager = nil
        networkClient = nil
        apiService = nil
        documentService = nil
        modelDownloader = nil
        offlineSync?.stop()
        offlineSync = nil
        networkMonitor = nil
        config = nil
        isInitialized = false
        cancellables.removeAll()
    }

    private func requireInitialized() throws -> SessionManager {
        guard isInitialized, let manager = sessionManager else {
            throw notInitializedError()
        }
        return manager
    }

    func requireDataManager() throws -> DataManager {
        try requireDM()
    }

    private func requireDM() throws -> DataManager {
        guard isInitialized, let dataManager else {
            throw notInitializedError()
        }
        return dataManager
    }

    private func requireTxnManager() throws -> TransactionManager {
        guard isInitialized, let transactionManager else {
            throw notInitializedError()
        }
        return transactionManager
    }

    internal func requireAPI() throws -> ScribeAPIServiceProtocol {
        guard isInitialized, let apiService else {
            throw notInitializedError()
        }
        return apiService
    }

    func requireNetworkClient() throws -> ScribeNetworkClient {
        guard isInitialized, let networkClient else {
            throw notInitializedError()
        }
        return networkClient
    }

    func requireDocumentService() throws -> ScribeDocumentServiceProtocol {
        guard isInitialized, let documentService else {
            throw notInitializedError()
        }
        return documentService
    }

    private func notInitializedError() -> ScribeError {
        ScribeError(
            code: .invalidConfig,
            message: "EkaScribe SDK not initialized. Call initialize() first."
        )
    }

    static func mapSession(_ session: SessionRecord) -> ScribeSession? {
        guard let stage = UploadStage(rawValue: session.uploadStage) else {
            return nil
        }
        return ScribeSession(
            sessionId: session.sessionId,
            createdAt: session.createdAt,
            updatedAt: session.updatedAt,
            state: session.state,
            chunkCount: session.chunkCount,
            uploadStage: stage
        )
    }

    func mapUserConfigs(_ response: GetConfigResponse) -> UserConfigs? {
        guard let data = response.data else { return nil }

        // Map consultation modes (plain array in JSON)
        let modes: [ConsultationMode] = data.consultationModes?.compactMap { item -> ConsultationMode? in
            guard let id = item.id, let name = item.name else { return nil }
            return ConsultationMode(id: id, name: name, desc: item.desc ?? "")
        } ?? []
        let consultationModes = ConsultationModeConfig(
            modes: modes,
            maxSelection: data.maxSelection?.consultationModes ?? 1
        )

        // Map supported languages (plain array in JSON)
        let languages: [SupportedLanguage] = data.supportedLanguages?.compactMap { item -> SupportedLanguage? in
            guard let id = item.id, let name = item.name else { return nil }
            return SupportedLanguage(id: id, name: name)
        } ?? []
        let supportedLanguages = SupportedLanguagesConfig(
            languages: languages,
            maxSelection: data.maxSelection?.supportedLanguages ?? 2
        )

        // Map output templates (plain array in JSON, key: supported_output_formats)
        let allTemplates: [ConfigOutputTemplate] = {
            // Combine supported_output_formats + my_templates, deduped
            var seen = Set<String>()
            var result: [ConfigOutputTemplate] = []
            for item in (data.supportedOutputFormats ?? []) + (data.myTemplates ?? []) {
                guard let id = item.id, let name = item.name, !seen.contains(id) else { continue }
                seen.insert(id)
                result.append(ConfigOutputTemplate(id: id, name: name))
            }
            return result
        }()
        let outputTemplates = OutputTemplatesConfig(
            templates: allTemplates,
            maxSelection: data.maxSelection?.supportedOutputFormats ?? 1
        )

        // Model configs not in JSON; leave empty
        let modelConfigs = ModelConfigs(modelTypes: [], maxSelection: 1)

        // Map selected preferences
        // consultation_mode is a plain string in JSON, resolve against modes list
        let selectedMode: ConsultationMode? = {
            guard let modeId = data.selectedPreferences?.consultationMode else { return nil }
            return modes.first { $0.id == modeId }
                ?? ConsultationMode(id: modeId, name: modeId.capitalized, desc: "")
        }()

        let selectedLangs: [SupportedLanguage] = data.selectedPreferences?.languages?.compactMap { item -> SupportedLanguage? in
            guard let id = item.id, let name = item.name else { return nil }
            return SupportedLanguage(id: id, name: name)
        } ?? []

        let selectedOutputs: [ConfigOutputTemplate] = data.selectedPreferences?.outputFormats?.compactMap { item -> ConfigOutputTemplate? in
            guard let id = item.id, let name = item.name else { return nil }
            return ConfigOutputTemplate(id: id, name: name)
        } ?? []

        // model_type is a plain string in JSON
        let selectedModelType: ModelType? = {
            guard let modelId = data.selectedPreferences?.modelType else { return nil }
            return ModelType(id: modelId, name: modelId.capitalized, desc: "")
        }()

        let selected = SelectedUserPreferences(
            consultationMode: selectedMode,
            languages: selectedLangs,
            outputTemplates: selectedOutputs,
            modelType: selectedModelType
        )

        return UserConfigs(
            consultationModes: consultationModes,
            supportedLanguages: supportedLanguages,
            outputTemplates: outputTemplates,
            selectedUserPreferences: selected,
            modelConfigs: modelConfigs
        )
    }
}
