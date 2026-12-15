import UIKit

/// Asks iOS for extra time to finish work the user started, such as ending a session right before
/// locking the phone. When the time runs out iOS suspends the app anyway; the session is then
/// picked up again on the next launch (see `OfflineSessionSync.recoverInterruptedStops`).
///
/// Begin and end both hop to the main queue, so they run in the order they were called.
final class BackgroundTaskGuard: @unchecked Sendable {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String, logger: Logger) {
        DispatchQueue.main.async { [self] in
            identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                logger.warn("BackgroundTask", "\(name) ran out of background time; it resumes on the next launch")
                self?.endOnMain()
            }
        }
    }

    func end() {
        DispatchQueue.main.async { [self] in endOnMain() }
    }

    private func endOnMain() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
