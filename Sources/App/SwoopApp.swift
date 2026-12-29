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

    /// The names of the permissions that are not granted. Never prompts.
    static var missing: [String] {
        [
            ("Accessibility", ScreenPermissions.hasAccessibility),
            ("Screen Recording", ScreenPermissions.hasScreenRecording),
            ("Input Monitoring", CGPreflightListenEventAccess()),
        ].filter { !$0.1 }.map { $0.0 }
    }

    static var title: String { title(missing: missing) }

    static func title(missing: [String]) -> String {
        missing.isEmpty ? "Permissions: granted" : "Permissions needed: \(missing.joined(separator: ", "))..."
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
        let screen = ScreenReader()
        let settling = Settling(screen: screen)
        let coordinator = TaskCoordinator(
            presenter: interface, screen: screen, model: client, hands: LiveHands(gate: gate),
            monitor: monitor, holdKeyModifiers: holdKey.modifiers, asksLess: true,
            isInstalled: { await InstalledApps.has($0) }, settleAfterAction: { await settling.wait() },
            pointer: { CGEvent(source: nil).map { ScreenPoint(x: Double($0.location.x), y: Double($0.location.y)) } })
        coordinator.connect(to: interface)
        coordinator.talkKeyWentDown = { ignore.talkKeyIsDown() }
        coordinator.isTalkKeyUp = { ignore.areModifiersUp || Self.areModifiersUp(holdKey) }
        coordinator.hasFirmInput = { [weak monitor] time in
            let parts = time.components
            let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
            return monitor?.hasFirmInput(since: ProcessInfo.processInfo.systemUptime - seconds) ?? true
        }
        interface.timingTitle = { [weak coordinator] in coordinator?.lastTimings?.summary }
        if let updater = Updater.bundled() {
            interface.updateEntry = PermissionsMenuEntry(title: { updater.title }, open: { updater.start() })
        }
        interface.start()
        self.interface = interface
        self.coordinator = coordinator
        self.client = client
        self.monitor = monitor
        client.prepare()
        Task {
            interface.showAvailableModels(await client.availableTiers())
        }
        if !Permissions.missing.isEmpty {
            // After launching is done, because the question waits for an answer.
            Task { Permissions.open() }
        }
    }

    /// What macOS says is held. Only for when the events that let go of the talk key were missed: after Swoop's own
    /// keys it can be wrong, but none are sent while the talk key is down.
    private static func areModifiersUp(_ key: HoldKey) -> Bool {
        let flags = CGEventSource.flagsState(.hidSystemState)
        return !(key.modifiers.contains(.control) && flags.contains(.maskControl))
            && !(key.modifiers.contains(.shift) && flags.contains(.maskShift))
            && !(key.modifiers.contains(.option) && flags.contains(.maskAlternate))
            && !(key.modifiers.contains(.command) && flags.contains(.maskCommand))
    }

    /// Opening the app again, as from Launchpad, shows the command bar: there is no window or Dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        interface?.openCommandBar()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
        interface?.shutdown()
        monitor?.stop()
        client?.shutdown()
    }
}
