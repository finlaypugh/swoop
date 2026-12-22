import Foundation
import SwoopShared

/// Short, plain descriptions of actions for the command bar and practice mode.
public enum ActionDescriber {
    private static let longestLabel = 40
    private static let longestTyped = 30

    /// For example: Click "Play". Long typed text is cut short, and never shown when a password field has the focus.
    public static func describe(_ action: Action, snapshot: ScreenSnapshot) -> String {
        switch action {
        case let .click(target, button, count):
            let verb = button == .right ? "Right-click" : (count > 1 ? "Double-click" : "Click")
            return "\(verb) \(name(of: target, snapshot))"
        case let .type(text):
            return describeTyping(text, snapshot)
        case let .key(stroke):
            return "Press \(keyName(stroke))"
        case let .scroll(direction, _, _):
            return "Scroll \(direction.rawValue)"
        case let .openApp(name):
            return "Open \(tidy(name, longestLabel))"
        case let .quitApp(name):
            return "Quit \(tidy(name, longestLabel))"
        case let .wait(seconds):
            return seconds == 1 ? "Wait 1 second" : "Wait \(String(format: "%g", seconds)) seconds"
        }
    }

    private static func describeTyping(_ text: String, _ snapshot: ScreenSnapshot) -> String {
        let length = text.count
        if KeyboardFocus(snapshot).isSecure { return "Type \(length) hidden characters" }
        let shown = "Type \u{201C}\(tidy(text, longestTyped))\u{201D}"
        return length > longestTyped ? "\(shown) (\(length) characters)" : shown
    }

    private static func name(of target: ClickTarget, _ snapshot: ScreenSnapshot) -> String {
        switch target {
        case .element:
            let label = tidy(target.element(in: snapshot)?.label ?? "", longestLabel)
            return label.isEmpty ? "an item with no label" : "\u{201C}\(label)\u{201D}"
        case let .imagePoint(_, _, label):
            // Only the model says so, and the wording makes that clear.
            return "the spot the model calls \u{201C}\(tidy(label, longestLabel))\u{201D}"
        }
    }

    private static func keyName(_ stroke: KeyStroke) -> String {
        let symbols: [(KeyModifier, String)] = [(.control, "\u{2303}"), (.option, "\u{2325}"), (.shift, "\u{21E7}"), (.command, "\u{2318}")]
        let held = symbols.filter { stroke.modifiers.contains($0.0) }.map { $0.1 }.joined()
        let names = ["forwarddelete": "Forward Delete", "pageup": "Page Up", "pagedown": "Page Down"]
        let key = names[stroke.key] ?? (stroke.key.count == 1 ? stroke.key.uppercased() : stroke.key.capitalized)
        return held + tidy(key, longestLabel)
    }

    /// One line, no invisible characters, cut to length.
    private static func tidy(_ text: String, _ longest: Int) -> String {
        var line = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(longest * 20) {
            if Scalars.isLineBreak(scalar) || scalar == "\t" {
                line.append(" ")
            } else if !Scalars.isControl(scalar), scalar.properties.generalCategory != .format {
                line.append(scalar)
            }
        }
        let clean = String(line).split(separator: " ").joined(separator: " ")
        return clean.count > longest ? String(clean.prefix(longest)) + "\u{2026}" : clean
    }
}
