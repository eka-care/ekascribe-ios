import Foundation

enum IdGenerator {
    static let maxSessionIdLength = 32

    static func sessionId() -> String {
        let hex = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return "i-" + hex.prefix(maxSessionIdLength - 2)
    }
    static func chunkId(sessionId: String, index: Int) -> String { "\(sessionId)_\(index)" }
}
