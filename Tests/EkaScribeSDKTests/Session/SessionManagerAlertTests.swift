import XCTest
@testable import EkaScribeSDK

final class SessionManagerAlertTests: XCTestCase {
    private var dataManager: MockDataManager!
    private var timeProvider: MockTimeProvider!
    private var delegate: MockEkaScribeDelegate!
    private var sut: SessionManager!

    private func makeSUT(promptSec: Int = 60, answerSec: Int = 30, maxSec: Int = 600) {
        let config = EkaScribeConfig(
            environment: .production,
            clientInfo: ScribeClientInfo(clientId: "test-client"),
            tokenStorage: MockTokenStorage(),
            debugMode: true,
            stillRecordingPromptSec: promptSec,
            stillRecordingAnswerSec: answerSec,
            maxRecordingSec: maxSec
        )
        dataManager = MockDataManager()
        timeProvider = MockTimeProvider()
        delegate = MockEkaScribeDelegate()
        sut = SessionManager(
            config: config,
            dataManager: dataManager,
            pipelineFactory: MockPipelineFactory(),
            transactionManager: MockTransactionManager(),
            chunkUploader: MockChunkUploader(),
            timeProvider: timeProvider,
            logger: MockLogger(),
            micPermissionChecker: MockMicPermissionChecker()
        )
        sut.setDelegate(delegate)
    }

    override func tearDown() {
        sut?.destroy()
        sut = nil
        super.tearDown()
    }

    private func start(patient: PatientDetail? = nil) async -> String? {
        var startedId: String?
        await sut.start(
            sessionConfig: SessionConfig(languages: ["en-IN"], mode: "dictation", modelType: "pro", patientDetails: patient),
            onStart: { startedId = $0 },
            onError: { _ in }
        )
        return startedId
    }

    private func advance(seconds: Int) {
        timeProvider.currentTime += seconds * 1000
    }

    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    func testRecordedDurationExcludesPausedTime() async {
        makeSUT()
        _ = await start()
        advance(seconds: 10)
        sut.pause()
        advance(seconds: 50)
        XCTAssertEqual(sut.recordedDurationMs, 10_000)
        sut.resume()
        let resumed = await waitFor { self.sut.currentState == .recording }
        XCTAssertTrue(resumed)
        advance(seconds: 5)
        XCTAssertEqual(sut.recordedDurationMs, 15_000)
    }

    func testStillRecordingPromptThenPausesWithoutAnswer() async {
        makeSUT()
        _ = await start()
        advance(seconds: 61)
        let prompted = await waitFor { self.delegate.raisedAlerts.contains(.stillRecording) }
        XCTAssertTrue(prompted)
        advance(seconds: 31)
        let paused = await waitFor { self.delegate.raisedAlerts.contains(.pausedNoResponse) }
        XCTAssertTrue(paused)
        XCTAssertEqual(sut.currentState, .paused)
    }

    func testConfirmingStillRecordingKeepsRecording() async {
        makeSUT()
        _ = await start()
        advance(seconds: 61)
        let prompted = await waitFor { self.delegate.raisedAlerts.contains(.stillRecording) }
        XCTAssertTrue(prompted)
        sut.confirmStillRecording()
        advance(seconds: 31)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(delegate.raisedAlerts.contains(.pausedNoResponse))
        XCTAssertEqual(sut.currentState, .recording)
    }

    func testDurationLimitEndsSession() async {
        makeSUT(promptSec: 10_000, maxSec: 120)
        _ = await start()
        advance(seconds: 121)
        let ended = await waitFor { self.delegate.raisedAlerts.contains(.durationLimitReached) }
        XCTAssertTrue(ended)
        XCTAssertNotEqual(sut.currentState, .recording)
    }

    func testPatientIsSavedInSessionMetadata() async throws {
        makeSUT()
        let patient = PatientDetail(age: 52, biologicalSex: "M", name: "Rahul Rao", patientId: "oid-1", visitId: "aid-1")
        let sessionId = await start(patient: patient)
        let id = try XCTUnwrap(sessionId)
        let saved = await waitFor { self.dataManager.sessions[id]?.sessionMetadata != nil }
        XCTAssertTrue(saved)
        let metadata = SessionPatientMetadata.decode(dataManager.sessions[id]?.sessionMetadata)
        XCTAssertEqual(metadata?.name, "Rahul Rao")
        XCTAssertEqual(metadata?.patientId, "oid-1")
        XCTAssertEqual(metadata?.visitId, "aid-1")
    }
}
