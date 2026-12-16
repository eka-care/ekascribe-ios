import XCTest
@testable import EkaScribeSDK

final class ForwardingLoggerTests: XCTestCase {
    private var entries: [ScribeLogEntry] = []
    private var sut: ForwardingLogger!

    override func setUp() {
        super.setUp()
        entries = []
        sut = ForwardingLogger(base: NoOpLogger(), handler: { [weak self] in self?.entries.append($0) })
        sut.activeSessionId = { "i-active" }
    }

    func testSessionIdFromMessageWins() {
        sut.error("SessionManager", "session failed session=i-abc code=x message=y", nil)
        XCTAssertEqual(entries.last?.sessionId, "i-abc")
    }

    func testFallsBackToActiveSession() {
        sut.warn("Pipeline", "Chunk upload failed", nil)
        XCTAssertEqual(entries.last?.sessionId, "i-active")
    }

    func testNilInMessageFallsBackToActiveSession() {
        sut.info("SessionManager", "pause requested session=nil state=idle")
        XCTAssertEqual(entries.last?.sessionId, "i-active")
    }

    func testOfflineSyncNeverUsesActiveSession() {
        sut.warn("OfflineSync", "Chunks still pending", nil)
        XCTAssertNil(entries.last?.sessionId)

        sut.error("OfflineSync", "sync failed session=i-old code=x message=y", nil)
        XCTAssertEqual(entries.last?.sessionId, "i-old")
    }

    func testNoActiveSession() {
        sut.activeSessionId = { nil }
        sut.warn("Pipeline", "Chunk upload failed", nil)
        XCTAssertNil(entries.last?.sessionId)
    }
}
