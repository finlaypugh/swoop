import AppKit
import ApplicationServices
import Foundation
import SwoopShared

/// What lies at a point on the screen. The snapshot the safety check sees covers only the front window, so this is
/// asked right before a click, for whatever window is really there.
enum ClickPlace: Equatable, Sendable {
    case harmless
    case passwordField
    case unreadable

    /// The answer to a question about one element.
    enum Answer<Value> {
        case value(Value)
        case nothing
        case failed
    }

    /// How far up to look: the hit may be a label or icon inside a password field.
    static let ancestors = 5

    /// Judges the element that was hit and the ones around it. Anything that cannot be read may be a password field.
    static func judge<Element>(
        _ hit: Element, isSecure: (Element) -> Bool?, parent: (Element) -> Answer<Element>
    ) -> ClickPlace {
        var element = hit
        for _ in 0...ancestors {
            guard let secure = isSecure(element) else { return .unreadable }
            if secure { return .passwordField }
            switch parent(element) {
            case .value(let next): element = next
            case .nothing: return .harmless
            case .failed: return .unreadable
            }
        }
        return .harmless
    }

    /// True when any of the names (role and subrole) says so, nil when one could not be read.
    static func isSecure(_ names: [Answer<String>]) -> Bool? {
        var isKnown = true
        for name in names {
            switch name {
            case .value(let text): if text == kAXSecureTextFieldSubrole { return true }
            case .nothing: break
            case .failed: isKnown = false
            }
        }
        return isKnown ? false : nil
    }

    // MARK: The real screen

    /// Its own queue, because an app that hangs makes the question wait for some seconds.
    private static let queue = DispatchQueue(label: "Swoop click check", qos: .userInteractive)

    static func read(at point: ScreenPoint) async -> ClickPlace {
        let menuBarOwner = await MainActor.run { NSWorkspace.shared.menuBarOwningApplication?.processIdentifier }
        return await withCheckedContinuation { done in
            queue.async { done.resume(returning: look(at: point, menuBarOwner: menuBarOwner)) }
        }
    }

    /// Asks only the app whose window is in front at the point, Swoop left out. Never the system-wide element: that
    /// would reach Swoop's click marker, and AppKit would then answer for Swoop's own views off the main thread.
    /// Windows of Swoop that do not let clicks through were ruled out before.
    /// The menu bar is drawn by the window server, which answers no question, so there the app whose menus it shows
    /// is asked.
    static func frontHit<Element>(
        at point: CGPoint, except ownProcessID: Int32, windows: [ScreenWindow]?, display: CGRect?,
        menuBarOwner: Int32? = nil, ask: (Int32) -> Element?
    ) -> Element? {
        guard let windows,
              let front = ScreenWindow.front(
                at: point, except: ownProcessID, windows: windows, display: display)
        else { return nil }
        guard front.isMenuBar else { return ask(front.processID) }
        guard let menuBarOwner, menuBarOwner != ownProcessID else { return nil }
        return ask(menuBarOwner)
    }

    private static func look(at point: ScreenPoint, menuBarOwner: Int32?) -> ClickPlace {
        let place = CGPoint(x: point.x, y: point.y)
        guard let hit = frontHit(
            at: place, except: SwoopWindows.ownProcessID, windows: ScreenWindow.onScreen(),
            display: ScreenWindow.displayBounds(at: place), menuBarOwner: menuBarOwner,
            ask: { element(in: AXUIElementCreateApplication($0), at: point) })
        else { return .unreadable }
        return judge(
            hit,
            isSecure: { isSecure([text(kAXSubroleAttribute, of: $0), text(kAXRoleAttribute, of: $0)]) },
            parent: { element in
                switch copy(kAXParentAttribute, of: element) {
                case .value(let value):
                    guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return .failed }
                    return .value(unsafeDowncast(value, to: AXUIElement.self))
                case .nothing: return .nothing
                case .failed: return .failed
                }
            })
    }

    private static func element(in root: AXUIElement, at point: ScreenPoint) -> AXUIElement? {
        var found: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &found)
        return result == .success ? found : nil
    }

    private static func text(_ attribute: String, of element: AXUIElement) -> Answer<String> {
        switch copy(attribute, of: element) {
        case .value(let value): return (value as? String).map(Answer.value) ?? .failed
        case .nothing: return .nothing
        case .failed: return .failed
        }
    }

    private static func copy(_ attribute: String, of element: AXUIElement) -> Answer<CFTypeRef> {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, attribute as CFString, &value) {
        case .success: return value.map(Answer.value) ?? .nothing
        case .noValue, .attributeUnsupported: return .nothing
        default: return .failed
        }
    }
}
