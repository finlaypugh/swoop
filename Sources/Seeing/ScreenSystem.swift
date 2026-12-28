import SwoopShared

/// The app in front.
struct FrontApp: Equatable, Sendable {
    var processID: Int32
    var bundleID: String
    var name: String
}

/// What was read from the front window.
struct WindowContents: Equatable, Sendable {
    var title: String?
    var elements: [UIElement] = []
    /// Nil when nothing has focus, and also when that could not be read.
    var focused: UIElement?
    /// False when any part could not be read, the focus included.
    var isComplete = true
}

/// The system calls the reader depends on, so the rest can be tested without permissions or a display.
protocol ScreenSystem: Sendable {
    var isAccessibilityAllowed: Bool { get }
    var isScreenRecordingAllowed: Bool { get }
    var isSecureInputActive: Bool { get }
    var ownProcessID: Int32 { get }
    func frontApp() async -> FrontApp?
    /// Blocks its thread while the other app answers, until `deadline` (system uptime) or cancellation, plus the few
    /// requests already under way.
    func readWindow(
        processID: Int32, deadline: Double, isCancelled: @escaping @Sendable () -> Bool
    ) -> WindowContents
    /// The front window of the app, including any open menus, in global points. Blocks like `readWindow`, for at most
    /// a few requests.
    func windowFrame(processID: Int32) -> ScreenRect?
    /// The title of the front window. Blocks like `windowFrame`.
    func windowTitle(processID: Int32) -> String?
}

extension ScreenSystem {
    func windowTitle(processID: Int32) -> String? { nil }
}
