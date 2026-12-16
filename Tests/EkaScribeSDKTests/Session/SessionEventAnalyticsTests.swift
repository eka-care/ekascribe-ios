import XCTest
@testable import EkaScribeSDK

/// The session events and metadata that host apps forward to analytics. Names and metadata keys
/// are shared across platforms, so dashboards read them the same way.
final class SessionEventAnalyticsTests: XCTestCase {
    private var dataManager: MockDataManager!
    private var pipelineFactory: MockPipelineFactory!
    private var transactionManager: MockTransactionManager!
    private var delegate: MockEkaScribeDelegate!
    private var sut: SessionManager!

    override func setUp() {
        super.setUp()
        let config = EkaScribeConfig(
            environment: .production,
            clientInfo: ScribeClientInfo(clientId: "test-client"),
            tokenStorage: MockTokenStorage(),
            debugMode: true
        )
        dataManager = MockDataManager()
        pipelineFactory = MockPipelineFactory()
        transactionManager = MockTransactionManager()
        delegate = MockEkaScribeDelegate()
        sut = SessionManager(
            config: config,
            dataManager: dataManager,
            pipelineFactory: pipelineFactory,
            transactionManager: transactionManager,
            chunkUploader: MockChunkUploader(),
            timeProvider: MockTimeProvider(),
            logger: MockLogger(),
            micPermissionChecker: MockMicPermissionChecker()
        )
        sut.setDelegate(delegate)
    }

    override func tearDown() {
        sut = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func startSession() async {
        await sut.start(
            sessionConfig: SessionConfig(languages: ["en-IN"], mode: "dictation", modelType: "pro"),
            onStart: { _ in },
            onError: { _ in }
        )
    }

    private func waitForState(_ expected: SessionState, timeout: TimeInterval = 2.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while sut.currentState != expected && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return sut.currentState == expected
    }

    private func events(_ name: SessionEventName) -> [SessionEvent] {
        delegate.emittedEvents.filter { $0.eventName == name }
    }

    // MARK: - Create session

    func testCreateSessionSuccessReplacesInitTransaction() async {
        transactionManager.initResult = .success(folderName: "240101", bid: "bid-1")
        await startSession()

        let created = events(.createSessionSuccess)
        XCTAssertEqual(created.count, 1)
        XCTAssertEqual(created.first?.metadata["bid"], "bid-1")
        XCTAssertNotNil(created.first?.metadata["folderName"])
        XCTAssertTrue(events(.initTransactionSuccess).isEmpty)
    }

    func testCreateSessionFailedCarriesError() async {
        transactionManager.initResult = .error(message: "Server down")
        await startSession()

        let failed = events(.createSessionFailed)
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(failed.first?.eventType, .error)
        XCTAssertEqual(failed.first?.metadata["error"], "Server down")
        XCTAssertTrue(events(.initTransactionFailed).isEmpty)
    }

    // MARK: - Pause

    func testUserPauseSendsReason() async {
        await startSession()
        sut.pause()

        XCTAssertEqual(events(.sessionPaused).first?.metadata["reason"], "USER")
    }

    // MARK: - Stop

    func testStopHappyPathSendsEndAndNoSkippedCommit() async {
        await startSession()
        sut.stop()
        let reached = await waitForState(.completed)
        XCTAssertTrue(reached)

        XCTAssertEqual(events(.endSessionSuccess).count, 1)
        XCTAssertTrue(events(.stopTransactionSuccess).isEmpty)
        // The session never reached the legacy commit stage, so no commit is reported.
        XCTAssertTrue(events(.commitTransactionSuccess).isEmpty)
        XCTAssertNotNil(events(.pipelineStopped).first?.metadata["chunkCount"])
    }

    func testEndSessionFailureIsReported() async {
        transactionManager.stopResult = .error(message: "stop server error")
        await startSession()
        sut.stop()
        let reached = await waitForState(.error)
        XCTAssertTrue(reached)

        let endFailed = events(.endSessionFailed)
        XCTAssertEqual(endFailed.count, 1)
        XCTAssertEqual(endFailed.first?.metadata["error"], "stop server error")

        let sessionFailed = events(.sessionFailed)
        XCTAssertEqual(sessionFailed.first?.metadata["errorCode"], "STOP_TRANSACTION_FAILED")
        XCTAssertEqual(sessionFailed.first?.metadata["error"], "stop server error")
    }

    func testPollFailuresSendPhase() async {
        transactionManager.pollResult = .failed(error: "transcription error")
        await startSession()
        sut.stop()
        let reached = await waitForState(.error)
        XCTAssertTrue(reached)

        let phases = events(.pollResultFailed).compactMap { $0.metadata["phase"] }
        XCTAssertEqual(phases, ["transcript", "output"])
    }

    // MARK: - Error codes

    func testErrorCodeAnalyticsName() {
        XCTAssertEqual(ErrorCode.noAudioRecorded.analyticsName, "NO_AUDIO_RECORDED")
        XCTAssertEqual(ErrorCode.retryExhausted.analyticsName, "RETRY_EXHAUSTED")
        XCTAssertEqual(ErrorCode.unknown.analyticsName, "UNKNOWN")
    }
}
