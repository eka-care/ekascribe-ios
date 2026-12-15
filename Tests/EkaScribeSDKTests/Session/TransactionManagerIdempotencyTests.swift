import XCTest
@testable import EkaScribeSDK

final class TransactionManagerIdempotencyTests: XCTestCase {
    private var apiService: MockScribeAPIService!
    private var dataManager: MockDataManager!
    private var sut: TransactionManager!
    private let sessionId = "s-1"

    override func setUp() async throws {
        try await super.setUp()
        apiService = MockScribeAPIService()
        dataManager = MockDataManager()
        sut = TransactionManager(
            apiService: apiService,
            dataManager: dataManager,
            chunkUploader: MockChunkUploader(),
            bucketName: "test-bucket",
            maxUploadRetries: 2,
            pollMaxRetries: 2,
            pollDelayMs: 1,
            networkMonitor: MockNetworkMonitor(),
            logger: MockLogger()
        )
        try await dataManager.saveSession(SessionRecord(
            sessionId: sessionId,
            createdAt: 0,
            updatedAt: 0,
            state: SessionState.recording.rawValue,
            uploadStage: TransactionStage.initialize.rawValue,
            folderName: "240101",
            bid: nil
        ))
    }

    private var config: SessionConfig {
        SessionConfig(languages: ["en-IN"], mode: "dictation", modelType: "pro")
    }

    private var stage: String? { dataManager.sessions[sessionId]?.uploadStage }

    func testCreateConflictCountsAsCreated() async {
        apiService.initResult = .serverError(statusCode: 409, message: "Session already exists")

        let result = await sut.initTransaction(sessionId: sessionId, sessionConfig: config, folderName: "240101")

        guard case .success = result else { return XCTFail("Expected success, got \(result)") }
        XCTAssertEqual(stage, TransactionStage.stop.rawValue)
    }

    func testCreateReturningAnotherSessionIsAnError() async {
        apiService.createdSessionIdOverride = "someone-else"

        let result = await sut.initTransaction(sessionId: sessionId, sessionConfig: config, folderName: "240101")

        guard case .error(_, let code) = result else { return XCTFail("Expected error, got \(result)") }
        XCTAssertEqual(code, .initTransactionFailed)
        XCTAssertEqual(stage, TransactionStage.initialize.rawValue)
    }

    func testCreateRefusedByServerStaysAnError() async {
        apiService.initResult = .serverError(statusCode: 403, message: "You're out of free sessions", errorCode: "txn_limit_exceeded")

        let result = await sut.initTransaction(sessionId: sessionId, sessionConfig: config, folderName: "240101")

        guard case .error(let message, let code) = result else { return XCTFail("Expected error, got \(result)") }
        XCTAssertEqual(code, .txnLimitReached)
        XCTAssertEqual(message, "You're out of free sessions")
    }

    func testEndAlreadyEndedCountsAsEnded() async {
        apiService.stopResult = .serverError(statusCode: 400, message: "Session already ended")

        let result = await sut.stopTransaction(sessionId: sessionId)

        guard case .success = result else { return XCTFail("Expected success, got \(result)") }
        XCTAssertEqual(stage, TransactionStage.analyzing.rawValue)
    }

    func testOtherEndBadRequestStaysAnError() async {
        apiService.stopResult = .serverError(statusCode: 400, message: "audio_files_sent is required")

        let result = await sut.stopTransaction(sessionId: sessionId)

        guard case .error = result else { return XCTFail("Expected error, got \(result)") }
    }

    func testExpiredResultIsFinal() async {
        apiService.getResultResult = .serverError(statusCode: 410, message: "Gone")

        let result = await sut.pollResult(sessionId: sessionId, templateId: nil)

        guard case .failed = result else { return XCTFail("Expected failed, got \(result)") }
        XCTAssertEqual(apiService.getResultCallCount, 1)
        XCTAssertEqual(stage, TransactionStage.failure.rawValue)
    }
}
