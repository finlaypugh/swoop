import SwoopShared

/// Waits after an action until the front window stops changing, so that the next step neither waits for nothing nor
/// reads a half-drawn window. Only for timing: the gate reads the screen again before anything is done.
struct Settling: Sendable {
    /// Before the first look, so that the app has had time to react at all.
    static let start = Duration.milliseconds(100)
    static let interval = Duration.milliseconds(50)
    /// Longest wait for a window that keeps changing.
    static let cap = Duration.milliseconds(1500)
    /// The whole wait when the window cannot show whether it is still changing.
    static let fixed = Duration.milliseconds(300)
    /// A window that takes longer than this to read is not read again and again.
    static let slowRead = Duration.milliseconds(100)

    let screen: any ScreenReading
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private struct Signature: Equatable {
        let app: AppInfo?
        let title: String?
        let count: Int
        let focusRole: String?
        let focusFrame: ScreenRect?
    }

    /// Returns at once when the task is cancelled.
    func wait() async {
        let begun = now()
        guard await pause(Self.start) else { return }
        var last: Signature?
        var same = 0
        // Until something has changed, the app may simply not have reacted yet.
        var hasChanged = false
        while !Task.isCancelled {
            let reading = now()
            let seen = await screen.snapshot()
            guard seen.isAccessibilityAvailable, seen.isComplete, !seen.elements.isEmpty,
                  reading.duration(to: now()) <= Self.slowRead else {
                let left = Self.fixed - begun.duration(to: now())
                if left > .zero { _ = await pause(left) }
                return
            }
            let signature = Signature(
                app: seen.app, title: seen.windowTitle, count: seen.elements.count,
                focusRole: seen.focused?.role, focusFrame: seen.focused?.frame)
            if let last, signature != last { hasChanged = true }
            same = signature == last ? same + 1 : 0
            last = signature
            let waited = begun.duration(to: now())
            // The same over two pauses, or as long as is worth waiting. Without a change, no less than the fixed wait.
            if waited >= Self.cap || same >= 2 && (hasChanged || waited >= Self.fixed) { return }
            guard await pause(Self.interval) else { return }
        }
    }

    private func pause(_ duration: Duration) async -> Bool {
        do { try await sleep(duration) } catch { return false }
        return true
    }
}
