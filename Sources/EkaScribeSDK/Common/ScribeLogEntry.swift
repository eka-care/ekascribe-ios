import Foundation

public enum ScribeLogLevel: String, Sendable {
    case debug
    case info
    case warning
    case error
}

public struct ScribeLogEntry: Sendable {
    public let level: ScribeLogLevel
    public let tag: String
    public let message: String
    public let errorDescription: String?
    public let sessionId: String?

    public init(level: ScribeLogLevel, tag: String, message: String, errorDescription: String? = nil, sessionId: String? = nil) {
        self.level = level
        self.tag = tag
        self.message = message
        self.errorDescription = errorDescription
        self.sessionId = sessionId
    }
}

public typealias ScribeLogHandler = @Sendable (ScribeLogEntry) -> Void
