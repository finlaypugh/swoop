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
    var focused: UIElement?
}

/// The system calls the reader depends on, so the rest can be tested without permissions or a display.
protocol ScreenSystem: Sendable {
    var isAccessibilityAllowed: Bool { get }
    var isScreenRecordingAllowed: Bool { get }
    var isSecureInputActive: Bool { get }
    var ownProcessID: Int32 { get }
    func frontApp() async -> FrontApp?
    func readWindow(processID: Int32) -> WindowContents
    /// The front window of the app, including any open menus, in global points.
    func windowFrame(processID: Int32) -> ScreenRect?
}
