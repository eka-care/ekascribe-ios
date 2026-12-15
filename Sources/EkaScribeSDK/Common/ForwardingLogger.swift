import Foundation

final class ForwardingLogger: Logger {
    static let consoleOnlyTags: Set<String> = ["API-REQ", "API-RES", "Recorder-Frame", "VAD-Frame"]

    private let base: Logger
    private let handler: ScribeLogHandler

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
        handler(ScribeLogEntry(level: level, tag: tag, message: message, errorDescription: error?.localizedDescription))
    }
}
