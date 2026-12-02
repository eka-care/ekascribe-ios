import Foundation

/// The v1 API around a finished session: its documents (read, save, publish, delete), the
/// records upload form for the published PDF, and the referral doctor search. Kept apart from
/// `ScribeAPIServiceProtocol`, which covers recording transactions.
protocol ScribeDocumentServiceProtocol: Sendable {
    func getSessionDetails(_ sessionId: String, presigned: Bool) async -> NetworkResult<SessionDetailsResponse>
    func getDocument(_ documentId: String) async -> NetworkResult<DocumentResponse>
    func saveDocument(_ request: SaveDocumentRequest) async -> NetworkResult<DocumentResponse>
    func deleteDocument(_ documentId: String) async -> NetworkResult<EmptyResponse>
    func publishDocument(sessionId: String, documentId: String, _ request: PublishDocumentRequest) async -> NetworkResult<EmptyResponse>
    func addSessionContext(_ sessionId: String, _ request: SessionContextRequest) async -> NetworkResult<EmptyResponse>
    func deleteSession(_ sessionId: String) async -> NetworkResult<EmptyResponse>
    func suggestDoctors(name: String, specialization: String?) async -> NetworkResult<DoctorSuggestionsResponse>
    func getVaultUploadForm(sessionId: String, documentId: String, documentType: String?) async -> NetworkResult<VaultUploadResponse>
    /// Posts a file to a presigned S3 form: its fields, then the file. No auth header is sent.
    func postForm(url: URL, fields: [String: String], file: Data, fileName: String, mimeType: String) async throws
    /// Downloads a presigned file. Presigned URLs carry their own signature, so no auth header is sent.
    func download(_ url: URL) async throws -> Data
    func upload(_ body: Data, to url: URL) async throws
}
