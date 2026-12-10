import Foundation

protocol ScribeAPIServiceProtocol {
    func createSession(_ request: CreateSessionRequest) async -> NetworkResult<CreateSessionResponse>
    func endSession(_ sessionId: String, _ request: EndSessionRequest) async -> NetworkResult<EndSessionResponse>
    func initTransaction(_ sessionId: String, _ request: InitTransactionRequest) async -> NetworkResult<InitTransactionResponse>
    func stopTransaction(_ sessionId: String, _ request: StopTransactionRequest) async -> NetworkResult<StopTransactionResponse>
    func commitTransaction(_ sessionId: String, _ request: StopTransactionRequest) async -> NetworkResult<StopTransactionResponse>
    func getTransactionResult(_ sessionId: String, templateId: String?) async -> NetworkResult<ScribeResultResponse>
    func convertTransactionResult(_ sessionId: String, templateId: String) async -> NetworkResult<TemplateConversionResponse>
    func updateSession(_ sessionId: String, _ request: [UpdateSessionRequestItem]) async -> NetworkResult<UpdateSessionResponse>
    func getTemplates() async -> NetworkResult<TemplatesResponse>
    func updateTemplates(_ request: UpdateTemplatesRequest) async -> NetworkResult<UpdateTemplateResponse>
    func getUserConfig() async -> NetworkResult<GetConfigResponse>
    func updateUserConfig(_ request: UpdateUserConfigRequest) async -> NetworkResult<UpdateUserConfigResponse>
    func getHistory(count: Int?, oid: String?) async -> NetworkResult<HistoryResponse>
}
