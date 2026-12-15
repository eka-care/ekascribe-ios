import XCTest
@testable import EkaScribeSDK

final class IdGeneratorTests: XCTestCase {

    func testSessionIdHasPrefix() {
        let id = IdGenerator.sessionId()
        XCTAssertTrue(id.hasPrefix("i-"), "Session ID should start with 'i-', got: \(id)")
    }

    func testSessionIdFitsSessionsAPI() {
        let id = IdGenerator.sessionId()
        XCTAssertEqual(id.count, 32, "Session ID must be at most 32 characters for /voice/v1/sessions")
        let hexPart = id.dropFirst("i-".count)
        XCTAssertTrue(hexPart.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "Session ID should be lowercase hex after the prefix")
    }

    func testSessionIdUniqueness() {
        let id1 = IdGenerator.sessionId()
        let id2 = IdGenerator.sessionId()
        XCTAssertNotEqual(id1, id2, "Two session IDs should be unique")
    }

    func testChunkIdFormat() {
        let sessionId = "test-ios-abc"
        let chunkId = IdGenerator.chunkId(sessionId: sessionId, index: 3)
        XCTAssertEqual(chunkId, "test-ios-abc_3")
    }

    func testChunkIdZeroIndex() {
        let chunkId = IdGenerator.chunkId(sessionId: "session-1", index: 0)
        XCTAssertEqual(chunkId, "session-1_0")
    }
}
