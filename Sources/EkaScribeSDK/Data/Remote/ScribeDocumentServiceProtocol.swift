import Foundation

protocol ScribeDocumentServiceProtocol: Sendable {
    func getSessionDetails(_ sessionId: String, presigned: Bool) async -> NetworkResult<SessionDetailsResponse>
    func getDocument(_ documentId: String) async -> NetworkResult<DocumentResponse>
    func saveDocument(_ request: SaveDocumentRequest) async -> NetworkResult<DocumentResponse>
    func deleteDocument(_ documentId: String) async -> NetworkResult<EmptyResponse>
    func publishDocument(sessionId: String, documentId: String, _ request: PublishDocumentRequest) async -> NetworkResult<EmptyResponse>
    func addSessionContext(_ sessionId: String, _ request: SessionContextRequest) async -> NetworkResult<EmptyResponse>
    func removeSessionContext(_ sessionId: String, _ request: SessionContextRequest) async -> NetworkResult<EmptyResponse>
    func updateSessionPatient(_ sessionId: String, _ request: UpdateSessionPatientRequest) async -> NetworkResult<EmptyResponse>
    func patchSessionAdditionalData(_ sessionId: String, _ request: UpdateSessionAdditionalDataRequest) async -> NetworkResult<EmptyResponse>
    func deleteSession(_ sessionId: String) async -> NetworkResult<EmptyResponse>
    func suggestDoctors(name: String, specialization: String?) async -> NetworkResult<DoctorSuggestionsResponse>
    func getVaultUploadForm(sessionId: String, documentId: String, documentType: String?) async -> NetworkResult<VaultUploadResponse>
    func postForm(url: URL, fields: [String: String], file: Data, fileName: String, mimeType: String) async throws
    func download(_ url: URL) async throws -> Data
    func upload(_ body: Data, to url: URL) async throws
}
