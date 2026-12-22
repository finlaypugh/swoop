import AppKit
import SwiftUI
@testable import SwoopDesign

/// A window outside the visible screen that is handed made-up key events directly. Nothing is sent to the
/// system or to another app.
@MainActor
final class TestWindow<Content: View> {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        /// The test process is not the active app, so the system never makes this window key.
        override var isKeyWindow: Bool { true }
    }

    private let window: KeyWindow
    private let host: NSHostingView<Content>

    init(_ view: Content) {
        _ = NSApplication.shared
        // Lets buttons take the focus, for this process only, whatever the Mac's own setting is.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleKeyboardUIMode"] = 3
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        window = KeyWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 500),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: view)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        settle()
    }

    /// Extra detail for a failure message.
    var state: String {
        let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        return "first responder: \(responder), keyboard access: \(NSApplication.shared.isFullKeyboardAccessEnabled)"
    }

    func show(_ view: Content) {
        host.rootView = view
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.close()
    }

    /// Lets SwiftUI handle what it was given. Only for checking that nothing happens.
    func settle() {
        run(for: 0.1)
    }

    func waitUntilConfirmWorks() {
        run(for: AnswerGate.confirmDelay + 0.1)
    }

    /// Waits up to five seconds for `condition`, so a slow machine does not fail the test.
    func wait(for condition: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < limit else { return false }
            run(for: 0.01)
        }
        return true
    }

    func press(_ key: TestKey) {
        guard let down = event(.keyDown, key), let up = event(.keyUp, key) else {
            preconditionFailure("could not make a key event")
        }
        if !host.performKeyEquivalent(with: down) {
            window.sendEvent(down)
        }
        run(for: 0.02)
        window.sendEvent(up)
    }

    private func run(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func event(_ type: NSEvent.EventType, _ key: TestKey) -> NSEvent? {
        NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: key.characters,
            charactersIgnoringModifiers: key.characters,
            isARepeat: false,
            keyCode: key.code
        )
    }
}

enum TestKey {
    case returnKey, enter, escape, space

    var characters: String {
        switch self {
        case .returnKey: return "\r"
        case .enter: return "\u{3}"
        case .escape: return "\u{1b}"
        case .space: return " "
        }
    }

    var code: UInt16 {
        switch self {
        case .returnKey: return 36
        case .enter: return 76
        case .escape: return 53
        case .space: return 49
        }
    }
}
