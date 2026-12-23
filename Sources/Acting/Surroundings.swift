import AppKit
import SwoopShared
import os

/// Who gets the keys that are pressed now.
enum KeyTarget: Equatable, Sendable {
    case swoop
    case app(processID: Int32, bundleID: String)
    case unknown
}

/// What the performer needs to know about the screen before each press.
protocol Surroundings: Sendable {
    func isOnDisplay(_ point: ScreenPoint) -> Bool
    /// True when a click or scroll there could reach one of Swoop's own windows, or when that cannot be told.
    /// Without a point: where the pointer is.
    func isSwoop(at point: ScreenPoint?) async -> Bool
    /// What a click there would hit, in any window of any app.
    func clickPlace(at point: ScreenPoint) async -> ClickPlace
    /// Known limit: a panel that takes the keys without its app coming to the front, such as Spotlight, is not seen.
    func keyTarget() async -> KeyTarget
}

/// The real screen.
struct LiveSurroundings: Surroundings {
    func isOnDisplay(_ point: ScreenPoint) -> Bool {
        ScreenWindow.displayBounds(at: CGPoint(x: point.x, y: point.y)) != nil
    }

    func isSwoop(at point: ScreenPoint?) async -> Bool {
        await MainActor.run {
            let known = SwoopWindows.shared.look()
            return ScreenWindow.mayTouch(
                known.clickable, of: SwoopWindows.ownProcessID,
                at: point.map { CGPoint(x: $0.x, y: $0.y) } ?? CGEvent(source: nil)?.location,
                windows: ScreenWindow.onScreen())
        }
    }

    func clickPlace(at point: ScreenPoint) async -> ClickPlace { await ClickPlace.read(at: point) }

    func keyTarget() async -> KeyTarget {
        await MainActor.run {
            if SwoopWindows.shared.look().hasKeys { return .swoop }
            guard let front = NSWorkspace.shared.frontmostApplication else { return .unknown }
            return front.processIdentifier == SwoopWindows.ownProcessID
                ? .swoop : .app(processID: front.processIdentifier, bundleID: front.bundleIdentifier ?? "")
        }
    }
}

/// A window on screen, of any app.
struct ScreenWindow: Equatable, Sendable {
    var number: Int
    var processID: Int32
    var layer: Int
    /// In global display coordinates, origin at the top left.
    var frame: CGRect
    /// The window server's own menu bar.
    var isMenuBar = false

    /// All visible windows, front to back. Nil when macOS does not say, also about only one. Needs no permission.
    static func onScreen() -> [ScreenWindow]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var windows: [ScreenWindow] = []
        for info in list {
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let processID = info[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            if info[kCGWindowAlpha as String] as? Double == 0 { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            // Only the window server's: another app may put a window on the same layer.
            let isMenuBar = layer == Int(CGWindowLevelForKey(.mainMenuWindow))
                && info[kCGWindowOwnerName as String] as? String == "Window Server"
            windows.append(ScreenWindow(
                number: number, processID: processID, layer: layer, frame: frame, isMenuBar: isMenuBar))
        }
        return windows
    }

    /// True when a click at the point could reach one of the given windows of the given process, or when the place or
    /// the windows are unknown. Also when another window lies on top: the order can change.
    static func mayTouch(
        _ numbers: Set<Int>, of processID: Int32, at point: CGPoint?, windows: [ScreenWindow]?
    ) -> Bool {
        guard let point, let windows else { return true }
        return windows.contains {
            $0.processID == processID && numbers.contains($0.number) && $0.frame.contains(point)
        }
    }

    /// The display that holds the point, or nil when none does.
    static func displayBounds(at point: CGPoint) -> CGRect? {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return nil }
        return CGDisplayBounds(display)
    }

    /// The window of another process than the given one that a click at the point goes to, as far as can be told.
    static func front(
        at point: CGPoint, except processID: Int32, windows: [ScreenWindow], display: CGRect?
    ) -> ScreenWindow? {
        windows.first { window in
            guard window.processID != processID, window.frame.contains(point) else { return false }
            guard window.layer > 0, let display else { return true }
            return !window.frame.contains(display)
        }
    }

    /// True when a click at the point goes to one of the given windows of the given process.
    static func isInFront(
        _ numbers: Set<Int>, of processID: Int32, at point: CGPoint, windows: [ScreenWindow], display: CGRect?
    ) -> Bool {
        for window in windows where window.frame.contains(point) {
            if window.processID == processID {
                if numbers.contains(window.number) { return true }
                // One that lets clicks through, such as the click marker.
                continue
            }
            // The Dock and others keep a see-through window over the whole display.
            if window.layer > 0, let display, window.frame.contains(display) { continue }
            return false
        }
        return false
    }
}

/// Keeps track of Swoop's own windows, for the interrupt monitor, which cannot wait for the main thread.
final class SwoopWindows: OwnWindowChecking, Sendable {
    static let shared = SwoopWindows()
    static let ownProcessID = ProcessInfo.processInfo.processIdentifier

    struct Known: Equatable, Sendable {
        /// Visible windows that do not let clicks through.
        var clickable: Set<Int> = []
        /// True when keys go to Swoop.
        var hasKeys = false
    }

    private struct State: Sendable {
        var known = Known()
        var isObserving = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func received(_ event: InterruptEvent) -> Bool {
        let known = state.withLock { $0.known }
        switch event.kind {
        case .keyDown, .modifiersChanged:
            return known.hasKeys
        case .mouseDown, .mouseMoved, .scroll:
            guard !known.clickable.isEmpty, let location = event.location,
                  let windows = ScreenWindow.onScreen()
            else { return false }
            let point = CGPoint(x: location.x, y: location.y)
            return ScreenWindow.isInFront(
                known.clickable, of: Self.ownProcessID, at: point, windows: windows,
                display: ScreenWindow.displayBounds(at: point))
        }
    }

    func refresh() {
        Task { @MainActor in
            self.observe()
            _ = self.look()
        }
    }

    /// The windows as they are now.
    @MainActor
    func look() -> Known {
        let app = NSApplication.shared
        let clickable = app.windows.filter { $0.isVisible && !$0.ignoresMouseEvents }.map { $0.windowNumber }
        let known = Known(clickable: Set(clickable), hasKeys: app.keyWindow != nil || app.isActive)
        state.withLock { $0.known = known }
        return known
    }

    /// Changes of focus must be known at once, not at the next refresh.
    @MainActor
    private func observe() {
        let isFirst = state.withLock { state -> Bool in
            defer { state.isObserving = true }
            return !state.isObserving
        }
        guard isFirst else { return }
        let names = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
        ]
        for name in names {
            // Lives as long as the app, so the token is not kept. AppKit posts these on the main thread.
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { _ = SwoopWindows.shared.look() }
            }
        }
    }
}
