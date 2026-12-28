import Foundation

/// Tells when the screen is locked or the screen saver starts. macOS has no public constants for these names.
@MainActor
final class LockWatcher: NSObject {
    nonisolated static let lockNames = ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"]

    private let onLock: () -> Void

    init(names: [String] = LockWatcher.lockNames, onLock: @escaping () -> Void) {
        self.onLock = onLock
        super.init()
        for name in names {
            // Swoop is hardly ever the active app, and an app that is not active gets these late by default.
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(locked(_:)), name: Notification.Name(name), object: nil,
                suspensionBehavior: .deliverImmediately)
        }
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    /// Called on the main thread, where the observer was added.
    @objc func locked(_ notification: Notification) {
        onLock()
    }
}
