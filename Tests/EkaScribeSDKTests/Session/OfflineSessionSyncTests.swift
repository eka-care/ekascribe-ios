import XCTest
@testable import EkaScribeSDK

final class OfflineSessionSyncTests: XCTestCase {
    private var apiService: MockScribeAPIService!
    private var dataManager: MockDataManager!
    private var delegate: MockEkaScribeDelegate!
    private var sut: OfflineSessionSync!
    private var ownerId: String?
    private let sessionId = "offline-1"
    private var nowMs = 0
    private let hourMs = 60 * 60 * 1000

    override func setUp() async throws {
        try await super.setUp()
        apiService = MockScribeAPIService()
        dataManager = MockDataManager()
        delegate = MockEkaScribeDelegate()
        let networkMonitor = MockNetworkMonitor()
        let transactionManager = TransactionManager(
            apiService: apiService,
            dataManager: dataManager,
            chunkUploader: MockChunkUploader(),
            bucketName: "test-bucket",
            maxUploadRetries: 2,
            pollMaxRetries: 2,
            pollDelayMs: 1,
            networkMonitor: networkMonitor,
            logger: MockLogger()
        )
        sut = OfflineSessionSync(
            dataManager: dataManager,
            transactionManager: transactionManager,
            chunkUploader: MockChunkUploader(),
            networkMonitor: networkMonitor,
            logger: MockLogger(),
            delegate: delegate,
            pollRounds: 2,
            now: { [unowned self] in self.nowMs },
            currentOwnerId: { [unowned self] in self.ownerId }
        )
    }

    private func saveQueuedSession(stage: TransactionStage, withChunk: Bool, awaitingSync: Bool = true, chunkPath: String = "/tmp/none.m4a", chunkState: UploadState = .success) async throws {
        var payload = OfflineSessionPayload(SessionConfig(languages: ["en-IN"], mode: "dictation", modelType: "pro"))
        payload.awaitingSync = awaitingSync
        try await dataManager.saveSession(SessionRecord(
            sessionId: sessionId,
            createdAt: 0,
            updatedAt: 0,
            state: SessionState.completed.rawValue,
            metadata: payload.encoded,
            uploadStage: stage.rawValue,
            folderName: "240101",
            bid: "bid"
        ))
        if withChunk {
            try await dataManager.saveChunk(AudioChunkRecord(
                chunkId: "\(sessionId)_0",
                sessionId: sessionId,
                chunkIndex: 0,
                filePath: chunkPath,
                fileName: "0.m4a",
                startTimeMs: 0,
                endTimeMs: 10_000,
                durationMs: 10_000,
                uploadState: chunkState.rawValue,
                createdAt: 0
            ))
        }
    }

    private func runAndWait(_ condition: @escaping () -> Bool) async -> Bool {
        sut.syncPending()
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        return condition()
    }

    private var payload: OfflineSessionPayload? {
        OfflineSessionPayload.decode(dataManager.sessions[sessionId]?.metadata)
    }

    private func markStopInFlight() async {
        await dataManager.updateOfflinePayload(sessionId) { $0.stopInFlight = true }
    }

    func testOnlyTheOwnerSeesAndSyncsARecording() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: true)
        dataManager.sessions[sessionId]?.ownerId = "doctor-a"

        ownerId = "doctor-b"
        let hiddenFromOthers = await sut.pendingRecords().isEmpty
        XCTAssertTrue(hiddenFromOthers)
        await sut.syncPendingAndWait()
        XCTAssertEqual(apiService.stopCallCount, 0)

        ownerId = nil
        await sut.syncPendingAndWait()
        XCTAssertEqual(apiService.stopCallCount, 0)
        XCTAssertEqual(payload?.awaitingSync, true)

        ownerId = "doctor-a"
        let synced = await runAndWait { self.apiService.stopCallCount == 1 }
        XCTAssertTrue(synced)
    }

    func testRecordingWithoutOwnerStillSyncs() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: true)
        ownerId = "doctor-b"
        let synced = await runAndWait { self.apiService.stopCallCount == 1 }
        XCTAssertTrue(synced)
    }

    func testNothingSyncsAfterStop() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: true)
        sut.stop()
        await sut.syncPendingAndWait()
        XCTAssertEqual(apiService.stopCallCount, 0)
        XCTAssertEqual(payload?.awaitingSync, true)
    }

    func testInterruptedStopIsQueuedForSync() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: true, awaitingSync: false)
        await markStopInFlight()

        await sut.recoverInterruptedStops()

        XCTAssertEqual(payload?.awaitingSync, true)
        XCTAssertNil(payload?.stopInFlight)
        XCTAssertEqual(dataManager.sessions[sessionId]?.state, SessionState.completed.rawValue)
        let pending = await sut.pendingRecords()
        XCTAssertEqual(pending.map(\.0.sessionId), [sessionId])
    }

    func testInterruptedStopOfSettledSessionIsIgnored() async throws {
        try await saveQueuedSession(stage: .completed, withChunk: true, awaitingSync: false)
        await markStopInFlight()

        await sut.recoverInterruptedStops()

        XCTAssertEqual(payload?.awaitingSync, false)
    }

    func testSessionWithoutStopMarkIsNotRecovered() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: true, awaitingSync: false)

        await sut.recoverInterruptedStops()

        XCTAssertEqual(payload?.awaitingSync, false)
    }

    func testEndedSessionWithoutNoteStaysQueued() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: true)
        apiService.getResultResult = .success(ScribeResultResponse(data: nil), statusCode: 202)

        let polled = await runAndWait { self.apiService.getResultCallCount >= 4 }

        XCTAssertTrue(polled)
        XCTAssertEqual(apiService.stopCallCount, 1)
        XCTAssertEqual(payload?.awaitingSync, true)
        XCTAssertNil(delegate.didFailSyncingError)
        XCTAssertEqual(dataManager.sessions[sessionId]?.uploadStage, TransactionStage.analyzing.rawValue)
    }

    func testNextRunPollsAgainWithoutEndingAgain() async throws {
        try await saveQueuedSession(stage: .analyzing, withChunk: true)
        apiService.getResultResult = .success(ScribeResultResponse(data: nil), statusCode: 202)

        let polled = await runAndWait { self.apiService.getResultCallCount >= 4 }

        XCTAssertTrue(polled)
        XCTAssertEqual(apiService.stopCallCount, 0)
        XCTAssertEqual(payload?.awaitingSync, true)
    }

    func testServerFailureIsFinal() async throws {
        try await saveQueuedSession(stage: .analyzing, withChunk: true)
        apiService.getResultResult = .serverError(statusCode: 410, message: "Gone")

        let failed = await runAndWait { self.delegate.didFailSyncingError != nil }

        XCTAssertTrue(failed)
        XCTAssertEqual(payload?.awaitingSync, false)
        let pending = await sut.pendingRecords()
        XCTAssertTrue(pending.isEmpty)
    }

    func testSessionWithNoAudioFailsInsteadOfEnding() async throws {
        try await saveQueuedSession(stage: .stop, withChunk: false)

        let failed = await runAndWait { self.delegate.didFailSyncingError != nil }

        XCTAssertTrue(failed)
        XCTAssertEqual(delegate.didFailSyncingError?.code, .noAudioRecorded)
        XCTAssertEqual(apiService.stopCallCount, 0)
        XCTAssertEqual(dataManager.sessions[sessionId]?.uploadStage, TransactionStage.failure.rawValue)
    }

    private func makeChunkFile() throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try Data([1, 2, 3]).write(to: url)
        return url.path
    }

    func testPendingSessionOlderThan24HoursExpires() async throws {
        let path = try makeChunkFile()
        try await saveQueuedSession(stage: .initialize, withChunk: true, chunkPath: path, chunkState: .pending)
        nowMs = 25 * hourMs

        await sut.expireStaleSessions()

        XCTAssertEqual(delegate.didFailSyncingError?.code, .sessionExpired)
        XCTAssertEqual(dataManager.sessions[sessionId]?.uploadStage, TransactionStage.failure.rawValue)
        XCTAssertEqual(payload?.awaitingSync, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        let pending = await sut.pendingRecords()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(apiService.initCallCount, 0)
    }

    func testPendingSessionYoungerThan24HoursIsKept() async throws {
        let path = try makeChunkFile()
        try await saveQueuedSession(stage: .initialize, withChunk: true, chunkPath: path, chunkState: .pending)
        nowMs = 23 * hourMs

        await sut.expireStaleSessions()

        XCTAssertNil(delegate.didFailSyncingError)
        XCTAssertEqual(dataManager.sessions[sessionId]?.uploadStage, TransactionStage.initialize.rawValue)
        XCTAssertEqual(payload?.awaitingSync, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        try? FileManager.default.removeItem(atPath: path)
    }

    func testOldLeftoverChunkFilesAreRemovedQuietly() async throws {
        let path = try makeChunkFile()
        try await saveQueuedSession(stage: .failure, withChunk: true, awaitingSync: false, chunkPath: path, chunkState: .failed)
        nowMs = 48 * hourMs

        await sut.expireStaleSessions()

        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(delegate.didFailSyncingError)
    }

    func testWaitingForSyncReturnsAfterThePass() async throws {
        try await saveQueuedSession(stage: .analyzing, withChunk: true)
        apiService.getResultResult = .serverError(statusCode: 410, message: "Gone")

        await sut.syncPendingAndWait()

        XCTAssertNotNil(delegate.didFailSyncingError)
        let stillPending = await sut.hasPendingSync()
        XCTAssertFalse(stillPending)
    }

    func testSignedOutSyncStaysPending() async throws {
        try await saveQueuedSession(stage: .initialize, withChunk: true)
        apiService.initResult = .serverError(statusCode: 401, message: "Unauthorized")

        await sut.syncPendingAndWait()

        XCTAssertEqual(apiService.initCallCount, 1)
        XCTAssertNil(delegate.didFailSyncingError)
        XCTAssertEqual(payload?.awaitingSync, true)
        XCTAssertNil(payload?.syncError)
    }
}
