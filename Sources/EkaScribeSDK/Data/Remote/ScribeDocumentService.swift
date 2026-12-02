import Foundation

/// Sessions and documents of the v1 API. Kept apart from `ScribeAPIServiceProtocol`, which
/// covers recording transactions.
protocol ScribeDocumentServiceProtocol: Sendable {
    func getSessionDetails(_ sessionId: String, presigned: Bool) async -> NetworkResult<SessionDetailsResponse>
    func getDocument(_ documentId: String) async -> NetworkResult<DocumentResponse>
    func saveDocument(_ request: SaveDocumentRequest) async -> NetworkResult<DocumentResponse>
    func deleteDocument(_ documentId: String) async -> NetworkResult<EmptyResponse>
    func publishDocument(sessionId: String, documentId: String, _ request: PublishDocumentRequest) async -> NetworkResult<EmptyResponse>
    func addSessionContext(_ sessionId: String, _ request: SessionContextRequest) async -> NetworkResult<EmptyResponse>
    func deleteSession(_ sessionId: String) async -> NetworkResult<EmptyResponse>
    func suggestDoctors(name: String, specialization: String?) async -> NetworkResult<DoctorSuggestionsResponse>
    /// Downloads a presigned file. Presigned URLs carry their own signature, so no auth header is sent.
    func download(_ url: URL) async throws -> Data
    func upload(_ body: Data, to url: URL) async throws
}

final class ScribeDocumentService: ScribeDocumentServiceProtocol, @unchecked Sendable {
    private let networkClient: ScribeNetworkClient
    private let urlSession: URLSession

    init(networkClient: ScribeNetworkClient, urlSession: URLSession = .shared) {
        self.networkClient = networkClient
        self.urlSession = urlSession
    }

    func getSessionDetails(_ sessionId: String, presigned: Bool) async -> NetworkResult<SessionDetailsResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.getSessionDetails(sessionId: sessionId, presigned: presigned))
    }

    func getDocument(_ documentId: String) async -> NetworkResult<DocumentResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.getDocument(documentId: documentId))
    }

    func saveDocument(_ request: SaveDocumentRequest) async -> NetworkResult<DocumentResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.saveDocument(body: request))
    }

    func deleteDocument(_ documentId: String) async -> NetworkResult<EmptyResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.deleteDocument(documentId: documentId))
    }

    func publishDocument(sessionId: String, documentId: String, _ request: PublishDocumentRequest) async -> NetworkResult<EmptyResponse> {
        await networkClient.execute(
            ScribeDocumentEndpoint.publishDocument(sessionId: sessionId, documentId: documentId, body: request)
        )
    }

    func addSessionContext(_ sessionId: String, _ request: SessionContextRequest) async -> NetworkResult<EmptyResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.addSessionContext(sessionId: sessionId, body: request))
    }

    func deleteSession(_ sessionId: String) async -> NetworkResult<EmptyResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.deleteSession(sessionId: sessionId))
    }

    func suggestDoctors(name: String, specialization: String?) async -> NetworkResult<DoctorSuggestionsResponse> {
        await networkClient.execute(ScribeDocumentEndpoint.suggestDoctors(name: name, specialization: specialization))
    }

    func download(_ url: URL) async throws -> Data {
        let (data, response) = try await urlSession.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ScribeException(code: .unknown, message: "Download failed with status \(http.statusCode)")
        }
        return data
    }

    func upload(_ body: Data, to url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await urlSession.upload(for: request, from: body)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ScribeException(code: .unknown, message: "Upload failed with status \(http.statusCode)")
        }
    }
}
