import XCTest
@testable import EkaScribeSDK

final class SessionManagerOfflineTests: XCTestCase {
    private var dataManager: MockDataManager!
    private var pipelineFactory: MockPipelineFactory!
    private var transactionManager: MockTransactionManager!
    private var networkMonitor: MockNetworkMonitor!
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
        networkMonitor = MockNetworkMonitor()
        delegate = MockEkaScribeDelegate()
        sut = SessionManager(
            config: config,
            dataManager: dataManager,
            pipelineFactory: pipelineFactory,
            transactionManager: transactionManager,
            chunkUploader: MockChunkUploader(),
            timeProvider: MockTimeProvider(),
            logger: MockLogger(),
            micPermissionChecker: MockMicPermissionChecker(),
            networkMonitor: networkMonitor
        )
        sut.setDelegate(delegate)
    }

    override func tearDown() {
        sut = nil
        super.tearDown()
    }

    private func start() async -> String? {
        var startedId: String?
        await sut.start(
            sessionConfig: SessionConfig(languages: ["en-IN"], mode: "dictation", modelType: "pro"),
            onStart: { startedId = $0 },
            onError: { _ in }
        )
        return startedId
    }

    private func waitForState(_ expected: SessionState, timeout: TimeInterval = 2.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while sut.currentState != expected && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return sut.currentState == expected
    }

    func testStartsRecordingWithoutServerWhenOffline() async {
        networkMonitor.isConnected = false

        let sessionId = await start()

        XCTAssertNotNil(sessionId)
        XCTAssertEqual(sut.currentState, .recording)
        XCTAssertEqual(transactionManager.initCallCount, 0)
        XCTAssertEqual(pipelineFactory.lastDeferUploads, true)
    }

    func testFallsBackToOfflineWhenStartHitsNetworkError() async {
        transactionManager.initResult = .error(message: "timed out", code: .networkUnavailable)

        let sessionId = await start()

        XCTAssertNotNil(sessionId)
        XCTAssertEqual(sut.currentState, .recording)
        XCTAssertEqual(pipelineFactory.lastDeferUploads, true)
    }

    func testOnlineStartUploadsAsItRecords() async {
        _ = await start()

        XCTAssertEqual(pipelineFactory.lastDeferUploads, false)
    }

    func testStoppingOfflineSessionQueuesItForSync() async {
        networkMonitor.isConnected = false
        let sessionId = await start()
        await addChunk(sessionId ?? "")

        sut.stop()

        let reached = await waitForState(.completed)
        XCTAssertTrue(reached, "Expected completed, got \(sut.currentState.rawValue)")
        XCTAssertEqual(delegate.didQueueSessionId, sessionId)
        XCTAssertEqual(transactionManager.retryCallCount, 0)
        XCTAssertEqual(transactionManager.stopCallCount, 0)
        XCTAssertNil(delegate.didFailError)
        let payload = OfflineSessionPayload.decode(dataManager.sessions[sessionId ?? ""]?.metadata)
        XCTAssertEqual(payload?.awaitingSync, true)
        XCTAssertEqual(payload?.languages, ["en-IN"])
    }

    func testEndFailingOnNetworkQueuesInsteadOfFailing() async {
        transactionManager.stopResult = .error(message: "offline", code: .networkUnavailable)
        let sessionId = await start()

        sut.stop()

        let reached = await waitForState(.completed)
        XCTAssertTrue(reached, "Expected completed, got \(sut.currentState.rawValue)")
        XCTAssertEqual(delegate.didQueueSessionId, sessionId)
        XCTAssertEqual(transactionManager.commitCallCount, 0)
        XCTAssertNil(delegate.didFailError)
    }

    func testUploadsFailingWhileOfflineQueuesSession() async {
        transactionManager.retryResult = false
        let sessionId = await start()
        networkMonitor.isConnected = false

        sut.stop()

        let reached = await waitForState(.completed)
        XCTAssertTrue(reached, "Expected completed, got \(sut.currentState.rawValue)")
        XCTAssertEqual(delegate.didQueueSessionId, sessionId)
    }

    func testServerErrorStillFails() async {
        transactionManager.stopResult = .error(message: "bad request")
        _ = await start()

        sut.stop()

        let reached = await waitForState(.error)
        XCTAssertTrue(reached)
        XCTAssertNil(delegate.didQueueSessionId)
        XCTAssertEqual(delegate.didFailError?.code, .stopTransactionFailed)
    }

    private func waitUntil(timeout: TimeInterval = 2.0, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    private func addChunk(_ sessionId: String) async {
        try? await dataManager.saveChunk(AudioChunkRecord(
            chunkId: "\(sessionId)_0",
            sessionId: sessionId,
            chunkIndex: 0,
            filePath: "/tmp/none.m4a",
            fileName: "0.m4a",
            startTimeMs: 0,
            endTimeMs: 10_000,
            durationMs: 10_000,
            createdAt: 0
        ))
    }

    func testNetworkBackMidRecordingCreatesSessionAndResumesUploads() async {
        networkMonitor.isConnected = false
        _ = await start()
        XCTAssertEqual(transactionManager.initCallCount, 0)

        networkMonitor.isConnected = true

        let resumed = await waitUntil { self.pipelineFactory.mockPipeline.resumedBid != nil }
        XCTAssertTrue(resumed)
        XCTAssertEqual(transactionManager.initCallCount, 1)
        XCTAssertEqual(pipelineFactory.mockPipeline.resumedBid, "test-bid")
        XCTAssertEqual(sut.currentState, .recording)
    }

    func testEndAfterReconnectFollowsOnlineFlow() async {
        networkMonitor.isConnected = false
        let sessionId = await start()
        networkMonitor.isConnected = true
        _ = await waitUntil { self.pipelineFactory.mockPipeline.resumedBid != nil }
        await addChunk(sessionId ?? "")

        sut.stop()

        _ = await waitUntil { self.transactionManager.stopCallCount == 1 }
        XCTAssertEqual(transactionManager.stopCallCount, 1)
        XCTAssertNil(delegate.didQueueSessionId)
    }

    func testReconnectStillOfflineKeepsRecordingOffline() async {
        networkMonitor.isConnected = false
        transactionManager.initResult = .error(message: "timed out", code: .networkUnavailable)
        _ = await start()

        networkMonitor.isConnected = true
        _ = await waitUntil { self.transactionManager.initCallCount == 1 }

        XCTAssertNil(pipelineFactory.mockPipeline.resumedBid)
        XCTAssertEqual(sut.currentState, .recording)
    }

    func testEndingOfflineWithNoAudioFails() async {
        networkMonitor.isConnected = false
        let sessionId = await start()

        sut.stop()

        let reached = await waitForState(.error)
        XCTAssertTrue(reached, "Expected error, got \(sut.currentState.rawValue)")
        XCTAssertNil(delegate.didQueueSessionId)
        XCTAssertEqual(delegate.didFailError?.code, .noAudioRecorded)
        XCTAssertEqual(dataManager.sessions[sessionId ?? ""]?.uploadStage, TransactionStage.failure.rawValue)
    }
}
