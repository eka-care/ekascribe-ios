import Foundation

final class ScribeAPIService: ScribeAPIServiceProtocol {
    private let networkClient: ScribeNetworkClient
    private let urlSession: URLSession

    init(networkClient: ScribeNetworkClient, urlSession: URLSession = .shared) {
        self.networkClient = networkClient
        self.urlSession = urlSession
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
        case .success(_, let statusCode):
            guard statusCode != 202 else {
                return .success(ScribeResultResponse(data: nil), statusCode: statusCode)
            }
            return await loadSessionResult(sessionId, statusCode: statusCode)
        case .serverError(let statusCode, let message, let errorCode):
            return .serverError(statusCode: statusCode, message: message, errorCode: errorCode)
        case .networkError(let error):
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
                return .serverError(statusCode: -1, message: "Session \(sessionId) has no details")
            }
            details = data
        case .serverError(let code, let message, let errorCode):
            return .serverError(statusCode: code, message: message, errorCode: errorCode)
        case .networkError(let error):
            return .networkError(error)
        case .unknownError(let error):
            return .unknownError(error)
        }

        do {
            let contents = try await downloadContents(ScribeResultAssembler.downloadableDocuments(details))
            return .success(ScribeResultAssembler.build(details, contents: contents), statusCode: statusCode)
        } catch {
            return .networkError(error)
        }
    }

    private func downloadContents(_ documents: [(documentId: String, url: URL)]) async throws -> [String: String] {
        let session = urlSession
        return try await withThrowingTaskGroup(of: (String, String?).self) { group in
            for document in documents {
                group.addTask {
                    let (data, response) = try await session.data(from: document.url)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw ScribeException(code: .unknown, message: "Document download failed with status \(http.statusCode)")
                    }
                    return (document.documentId, ScribeResultAssembler.base64Content(data))
                }
            }
            var contents: [String: String] = [:]
            for try await (documentId, content) in group {
                contents[documentId] = content
            }
            return contents
        }
    }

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
