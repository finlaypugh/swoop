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
    private var log: [String] = []

    private func note(_ step: String) {
        log.append("\(step)=\(window.firstResponder.map { String(describing: type(of: $0)).prefix(40) } ?? "none")")
    }

    init(_ view: Content, size: CGSize = CGSize(width: 500, height: 500)) {
        KeyboardNavigation.turnOnForThisProcess()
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
        note("shown")
        // Sends the "became key" notifications that the system only sends to the active app's window.
        window.becomeKey()
        settle()
        note("becomeKey")
        if window.firstResponder === window {
            window.makeFirstResponder(host)
            settle()
            note("host accepts \(host.acceptsFirstResponder)")
        }
        if window.firstResponder === window {
            window.selectNextKeyView(nil)
            settle()
            note("next key view")
        }
    }

    /// Extra detail for a failure message.
    var state: String {
        let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        let access = NSApplication.shared.isFullKeyboardAccessEnabled
        return "\(log) first responder: \(responder), keyboard access: \(access), tree: \(Self.describe(host, depth: 0))"
    }

    private static func describe(_ element: Any, depth: Int) -> String {
        guard depth < 12, let element = element as? NSAccessibilityProtocol else { return "?" }
        let children = (element.accessibilityChildren() ?? []).map { describe($0, depth: depth + 1) }
        let name = "\(element.accessibilityRole()?.rawValue ?? "-"):\(element.accessibilityLabel() ?? "-")"
        return name + "@\(element.accessibilityFrame())" + "[" + children.joined(separator: ", ") + "]"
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

    /// Clicks at a point measured from the bottom right corner of the content.
    func click(fromRight x: CGFloat, fromBottom y: CGFloat) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: CGPoint(x: host.bounds.width - x, y: y),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { preconditionFailure("could not make a click event") }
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

/// Makes buttons focusable whatever the Mac's own "Keyboard navigation" setting is. Only this test process
/// sees the change; the setting itself is not touched.
@MainActor
private enum KeyboardNavigation {
    static func turnOnForThisProcess() {
        _ = once
    }

    private static let once: Void = {
        _ = NSApplication.shared
        let alwaysOn: @convention(block) (AnyObject) -> Bool = { _ in true }
        let getter = #selector(getter: NSApplication.isFullKeyboardAccessEnabled)
        class_replaceMethod(NSApplication.self, getter, imp_implementationWithBlock(alwaysOn), "B@:")
    }()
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
