import Foundation
import SwoopShared

/// Short, plain descriptions of actions for the command bar and practice mode.
public enum ActionDescriber {
    private static let longestLabel = 40
    private static let longestTyped = 30

    /// For example: Click "Play". Long typed text is cut short, and never shown when a password field has the focus.
    /// With `point`, a click on a spot in the image is named after what Swoop itself found there.
    public static func describe(_ action: Action, snapshot: ScreenSnapshot, point: ScreenPoint? = nil) -> String {
        switch action {
        case let .click(target, button, count):
            let verb = button == .right ? "Right-click" : (count > 1 ? "Double-click" : "Click")
            return "\(verb) \(name(of: target, snapshot, point))"
        case let .type(text):
            return describeTyping(text, snapshot)
        case let .key(stroke):
            let press = "Press \(keyName(stroke))"
            guard stroke.key == "space", let focused = snapshot.focused, Roles.pressable.contains(focused.role) else { return press }
            return "\(press) on \(quoted(focused.label))"
        case let .scroll(direction, _, _):
            return "Scroll \(direction.rawValue)"
        case let .openApp(name):
            return "Open \(ScreenText.clean(name, limit: longestLabel))"
        case let .quitApp(name):
            return "Quit \(ScreenText.clean(name, limit: longestLabel))"
        case let .openSite(site):
            return "Open \(site.name)"
        case let .wait(seconds):
            return seconds == 1 ? "Wait 1 second" : "Wait \(String(format: "%g", seconds)) seconds"
        }
    }

    private static func describeTyping(_ text: String, _ snapshot: ScreenSnapshot) -> String {
        let length = text.unicodeScalars.count
        if KeyboardFocus(snapshot).isSecure { return "Type \(length) hidden characters" }
        let shown = "Type \u{201C}\(ScreenText.clean(text, limit: longestTyped))\u{201D}"
        return length > longestTyped ? "\(shown) (\(length) characters)" : shown
    }

    private static func name(of target: ClickTarget, _ snapshot: ScreenSnapshot, _ point: ScreenPoint?) -> String {
        switch target {
        case .element:
            let chosen = target.element(in: snapshot)
            let name = quoted(chosen?.label ?? "")
            // A button on top of the chosen row is what the click really presses.
            guard let point, let chosen, !Roles.pressable.contains(chosen.role),
                  let button = SafetyPolicy.touched(at: point, target: chosen, snapshot: snapshot).first(where: {
                      Roles.pressable.contains($0.role) && $0.frame.contains(point)
                  }) else { return name }
            return "\(quoted(button.label)) on \(name)"
        case let .imagePoint(_, _, label):
            let said = "\u{201C}\(ScreenText.clean(label, limit: longestLabel))\u{201D}"
            guard let point, let found = SafetyPolicy.touched(at: point, target: nil, snapshot: snapshot)
                .first(where: { SafetyPolicy.names($0, at: point) }) else {
                // Only the model says so, and the wording makes that clear.
                return "the spot the model calls \(said)"
            }
            let seen = "\u{201C}\(ScreenText.clean(found.label, limit: longestLabel))\u{201D}"
            return seen == said ? seen : "\(seen) (the model calls it \(said))"
        }
    }

    private static func quoted(_ label: String) -> String {
        let label = ScreenText.clean(label, limit: longestLabel)
        return label.isEmpty ? "an item with no label" : "\u{201C}\(label)\u{201D}"
    }

    private static func keyName(_ stroke: KeyStroke) -> String {
        let symbols: [(KeyModifier, String)] = [(.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"), (.command, "\u{2318}")]
        let held = symbols.filter { stroke.modifiers.contains($0.0) }.map { $0.1 }.joined()
        let names = ["forwarddelete": "Forward Delete", "pageup": "Page Up", "pagedown": "Page Down"]
        let key = names[stroke.key] ?? (stroke.key.count == 1 ? stroke.key.uppercased() : stroke.key.capitalized)
        return held + ScreenText.clean(key, limit: longestLabel)
    }
}
