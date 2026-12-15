import Foundation

final class ScribeAPIService: ScribeAPIServiceProtocol {
    private let networkClient: ScribeNetworkClient
    private let urlSession: URLSession
    private let logger: Logger

    init(networkClient: ScribeNetworkClient, urlSession: URLSession = .shared, logger: Logger = NoOpLogger()) {
        self.networkClient = networkClient
        self.urlSession = urlSession
        self.logger = logger
    }

    func createSession(_ request: CreateSessionRequest) async -> NetworkResult<CreateSessionResponse> {
        await networkClient.execute(ScribeEndpoint.createSession(body: request))
    }

    func endSession(_ sessionId: String, _ request: EndSessionRequest) async -> NetworkResult<EndSessionResponse> {
        await networkClient.execute(ScribeEndpoint.endSession(sessionId: sessionId, body: request))
    }

    func initTransaction(_ sessionId: String, _ request: InitTransactionRequest) async -> NetworkResult<InitTransactionResponse> {
        await networkClient.execute(ScribeEndpoint.initTransaction(sessionId: sessionId, body: request))
    }

    func stopTransaction(_ sessionId: String, _ request: StopTransactionRequest) async -> NetworkResult<StopTransactionResponse> {
        await networkClient.execute(ScribeEndpoint.stopTransaction(sessionId: sessionId, body: request))
    }

    func commitTransaction(_ sessionId: String, _ request: StopTransactionRequest) async -> NetworkResult<StopTransactionResponse> {
        await networkClient.execute(ScribeEndpoint.commitTransaction(sessionId: sessionId, body: request))
    }

    func getTransactionResult(_ sessionId: String, templateId: String? = nil) async -> NetworkResult<ScribeResultResponse> {
        let status: NetworkResult<SessionStatusResponse> = await networkClient.execute(
            ScribeEndpoint.getSession(sessionId: sessionId, templateId: templateId)
        )
        switch status {
        case .success(let response, let statusCode):
            logger.debug("Poll", "session=\(sessionId) template=\(templateId ?? "all") http=\(statusCode) status=\(response.status ?? "nil")")
            guard statusCode != 202 else {
                return .success(ScribeResultResponse(data: nil), statusCode: statusCode)
            }
            var result = await loadSessionResult(sessionId, statusCode: statusCode)
            if case .success(var loaded, let code) = result {
                loaded.sessionStatus = response.status
                result = .success(loaded, statusCode: code)
            }
            return result
        case .serverError(let statusCode, let message, let errorCode):
            logger.warn("Poll", "session=\(sessionId) template=\(templateId ?? "all") http=\(statusCode) code=\(errorCode ?? "nil") message=\(message)", nil)
            return .serverError(statusCode: statusCode, message: message, errorCode: errorCode)
        case .networkError(let error):
            logger.warn("Poll", "session=\(sessionId) network error", error)
            return .networkError(error)
        case .unknownError(let error):
            return .unknownError(error)
        }
    }

    func getSessionResult(_ sessionId: String) async -> NetworkResult<ScribeResultResponse> {
        await loadSessionResult(sessionId, statusCode: 200)
    }

    func convertTransactionResult(_ sessionId: String, templateId: String) async -> NetworkResult<TemplateConversionResponse> {
        await networkClient.execute(ScribeEndpoint.processTemplate(sessionId: sessionId, templateId: templateId))
    }

    private func loadSessionResult(_ sessionId: String, statusCode: Int) async -> NetworkResult<ScribeResultResponse> {
        let detailsResult: NetworkResult<SessionDetailsResponse> = await networkClient.execute(
            ScribeDocumentEndpoint.getSessionDetails(sessionId: sessionId, presigned: true)
        )
        let details: SessionDetailsDTO
        switch detailsResult {
        case .success(let response, _):
            guard let data = response.data else {
                logger.warn("Documents", "session=\(sessionId) details have no data", nil)
                return .serverError(statusCode: -1, message: "Session \(sessionId) has no details")
            }
            details = data
        case .serverError(let code, let message, let errorCode):
            logger.warn("Documents", "session=\(sessionId) details http=\(code) message=\(message)", nil)
            return .serverError(statusCode: code, message: message, errorCode: errorCode)
        case .networkError(let error):
            return .networkError(error)
        case .unknownError(let error):
            return .unknownError(error)
        }

        let documents = details.documents ?? []
        logger.debug("Documents", "session=\(sessionId) status=\(details.status ?? "nil") documents=\(documents.map { "\($0.documentId ?? "nil")[\($0.documentType ?? $0.type ?? "nil")/\($0.templateId ?? "nil")]=\($0.status ?? "nil") url=\(($0.presignedUrl ?? $0.downloadUrl) == nil ? "no" : "yes") errors=\($0.errors?.compactMap { $0?.msg } ?? [])" })")
        let downloadable = ScribeResultAssembler.downloadableDocuments(details)
        do {
            let contents = try await downloadContents(downloadable)
            logger.debug("Documents", "session=\(sessionId) downloaded=\(contents.count)/\(downloadable.count)")
            return .success(ScribeResultAssembler.build(details, contents: contents), statusCode: statusCode)
        } catch {
            logger.warn("Documents", "session=\(sessionId) download failed", error)
            return .networkError(error)
        }
    }

    private func downloadContents(_ documents: [(documentId: String, url: URL)]) async throws -> [String: String] {
        let session = urlSession
        let logger = logger
        let attempts = Self.downloadAttempts
        return await withTaskGroup(of: (String, String?).self) { group in
            for document in documents {
                group.addTask {
                    for attempt in 1...attempts {
                        do {
                            let (data, response) = try await session.data(from: document.url)
                            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                                throw ScribeException(code: .unknown, message: "Document download failed with status \(http.statusCode)")
                            }
                            return (document.documentId, ScribeResultAssembler.base64Content(data))
                        } catch {
                            logger.warn("Documents", "download attempt \(attempt)/\(attempts) failed document=\(document.documentId)", error)
                            guard attempt < attempts else { break }
                            try? await Task.sleep(nanoseconds: 500_000_000)
                        }
                    }
                    return (document.documentId, nil)
                }
            }
            var contents: [String: String] = [:]
            for await (documentId, content) in group {
                if let content { contents[documentId] = content }
            }
            return contents
        }
    }

    private static let downloadAttempts = 3

    func getTemplates() async -> NetworkResult<TemplatesResponse> {
        await networkClient.execute(ScribeEndpoint.getTemplates)
    }

    func updateTemplates(_ request: UpdateTemplatesRequest) async -> NetworkResult<UpdateTemplateResponse> {
        await networkClient.execute(ScribeEndpoint.updateTemplates(body: request))
    }

    func getUserConfig() async -> NetworkResult<GetConfigResponse> {
        await networkClient.execute(ScribeEndpoint.getUserConfig)
    }

    func updateUserConfig(_ request: UpdateUserConfigRequest) async -> NetworkResult<UpdateUserConfigResponse> {
        await networkClient.execute(ScribeEndpoint.updateUserConfig(body: request))
    }

    func getHistory(count: Int?, oid: String?) async -> NetworkResult<HistoryResponse> {
        await networkClient.execute(ScribeEndpoint.getHistory(count: count, oid: oid))
    }
}
