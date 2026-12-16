import Foundation

final class ForwardingLogger: Logger {
    static let consoleOnlyTags: Set<String> = ["API-REQ", "API-RES", "Recorder-Frame", "VAD-Frame"]

    static let backgroundSessionTags: Set<String> = ["OfflineSync"]

    private let base: Logger
    private let handler: ScribeLogHandler
    private let lock = NSLock()
    private var activeSessionIdProvider: (() -> String?)?

    var activeSessionId: (() -> String?)? {
        get { lock.withLock { activeSessionIdProvider } }
        set { lock.withLock { activeSessionIdProvider = newValue } }
    }

    init(base: Logger, handler: @escaping ScribeLogHandler) {
        self.base = base
        self.handler = handler
    }

    func debug(_ tag: String, _ message: String) {
        base.debug(tag, message)
        forward(.debug, tag, message, nil)
    }

    func info(_ tag: String, _ message: String) {
        base.info(tag, message)
        forward(.info, tag, message, nil)
    }

    func warn(_ tag: String, _ message: String, _ error: Error?) {
        base.warn(tag, message, error)
        forward(.warning, tag, message, error)
    }

    func error(_ tag: String, _ message: String, _ error: Error?) {
        base.error(tag, message, error)
        forward(.error, tag, message, error)
    }

    private func forward(_ level: ScribeLogLevel, _ tag: String, _ message: String, _ error: Error?) {
        guard !Self.consoleOnlyTags.contains(tag) else { return }
        handler(ScribeLogEntry(
            level: level,
            tag: tag,
            message: message,
            errorDescription: error?.localizedDescription,
            sessionId: sessionId(tag: tag, message: message)
        ))
    }

    func sessionId(tag: String, message: String) -> String? {
        if let range = message.range(of: #"session=[^\s,)]+"#, options: .regularExpression) {
            let id = message[range].dropFirst("session=".count)
            if id != "nil" { return String(id) }
        }
        guard !Self.backgroundSessionTags.contains(tag) else { return nil }
        return activeSessionId?()
    }
}
