import AppKit
import SwoopActing
import SwoopBrain
import SwoopInterface
import SwoopSeeing
import SwoopShared

/// The permissions Swoop needs, and what they allow.
@MainActor
enum Permissions {
    static let explanation = """
    Swoop needs Accessibility to read the front window, and to click and type. It needs Screen Recording for when \
    the text of the window is not enough. A picture taken then can show the whole display, including windows of \
    other apps, and is sent to Claude. Input Monitoring lets Swoop see double Escape, which stops a task.
    """

    static var title: String {
        ScreenPermissions.hasAccessibility && ScreenPermissions.hasScreenRecording
            ? "Permissions: granted" : "Permissions needed..."
    }

    static func open() {
        let alert = NSAlert()
        alert.messageText = "Swoop's permissions"
        alert.informativeText = explanation
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not now")
        NSApplication.shared.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ScreenPermissions.requestAccessibility()
        ScreenPermissions.requestScreenRecording()
        InterruptMonitor.requestInputMonitoring()
    }
}

/// Puts the parts together and runs the menu bar app.
@MainActor
final class SwoopApp: NSObject, NSApplicationDelegate {
    private var interface: InterfaceController?
    private var coordinator: TaskCoordinator?
    private var client: ClaudeClient?
    private var monitor: InterruptMonitor?

    static func run() {
        let application = NSApplication.shared
        let delegate = SwoopApp()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        // The application holds its delegate weakly.
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let holdKey = HoldKey.standard
        let gate = StopGate()
        let ignore = HoldKeyIgnore(holdKey)
        let monitor = InterruptMonitor(gate: gate, ignoring: { ignore.ignores($0) })
        let client = ClaudeClient()
        let interface = InterfaceController(
            permissions: PermissionsMenuEntry(title: { Permissions.title }, open: { Permissions.open() }),
            holdKey: holdKey)
        let coordinator = TaskCoordinator(
            presenter: interface, screen: ScreenReader(), model: client, hands: LiveHands(gate: gate),
            monitor: monitor, holdKeyModifiers: holdKey.modifiers, asksLess: true)
        interface.delegate = coordinator
        interface.start()
        self.interface = interface
        self.coordinator = coordinator
        self.client = client
        self.monitor = monitor
        client.prepare()
        Task {
            interface.showAvailableModels(await client.availableTiers())
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
        interface?.shutdown()
        monitor?.stop()
        client?.shutdown()
    }
}
