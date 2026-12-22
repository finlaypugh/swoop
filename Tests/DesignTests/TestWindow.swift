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

        var unhandledKeyCodes: [UInt16] = []

        /// Only called for keys that nothing in the window handled.
        override func keyDown(with event: NSEvent) {
            unhandledKeyCodes.append(event.keyCode)
        }
    }

    private let window: KeyWindow
    private let host: NSHostingView<Content>

    init(_ view: Content, size: CGSize = CGSize(width: 500, height: 500)) {
        _ = NSApplication.shared
        window = KeyWindow(
            contentRect: NSRect(origin: CGPoint(x: -5000, y: -5000), size: size),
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
        becomeKey()
        settle()
    }

    /// Sends the "became key" notification that the system only sends to the active app's window.
    func becomeKey() {
        window.becomeKey()
    }

    /// The pressed keys that no view or shortcut handled, oldest first.
    var unhandledKeys: [TestKey] {
        window.unhandledKeyCodes.compactMap { code in TestKey.allCases.first { $0.code == code } }
    }

    /// Extra detail for a failure message.
    var state: String {
        let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        return "first responder: \(responder), host can be: \(host.acceptsFirstResponder)"
    }

    func show(_ view: Content) {
        host.rootView = view
        host.layoutSubtreeIfNeeded()
    }

    /// What the window's content looks like, at one or two pixels per point.
    func bitmap() -> NSBitmapImageRep? {
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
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

    /// Clicks at a point measured from the bottom right corner of the content. The events go through the
    /// app's own queue, so that they are its current event while they are handled.
    /// - Parameter time: When the click was made, if not now.
    func click(fromRight x: CGFloat, fromBottom y: CGFloat, at time: TimeInterval? = nil) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let made = NSEvent.mouseEvent(
                with: type,
                location: CGPoint(x: host.bounds.width - x, y: y),
                modifierFlags: [],
                timestamp: time ?? ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { preconditionFailure("could not make a click event") }
            let app = NSApplication.shared
            app.postEvent(made, atStart: true)
            guard let event = app.nextEvent(
                matching: NSEvent.EventTypeMask(rawValue: 1 << UInt64(type.rawValue)),
                until: Date().addingTimeInterval(1),
                inMode: .default,
                dequeue: true
            ) else { preconditionFailure("the click event did not arrive") }
            window.sendEvent(event)
            run(for: 0.02)
        }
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

enum TestKey: CaseIterable {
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
