import Foundation
import SwoopShared

/// The outcome of the safety checks and the rule behind it.
public struct SafetyAssessment: Equatable, Sendable {
    public let verdict: SafetyVerdict
    /// The rule that fired, or nil when the action is allowed.
    public let rule: SafetyRule?

    static let allow = SafetyAssessment(verdict: .allow, rule: nil)

    static func ask(_ rule: SafetyRule, _ reason: String) -> SafetyAssessment {
        SafetyAssessment(verdict: .ask(reason: reason), rule: rule)
    }

    static func block(_ rule: SafetyRule, _ reason: String) -> SafetyAssessment {
        SafetyAssessment(verdict: .block(reason: reason), rule: rule)
    }

    static func ask(_ kind: RiskKind) -> SafetyAssessment {
        switch kind {
        case .send: return ask(.sending, "This may send or share something.")
        case .delete: return ask(.deleting, "This may delete or discard something.")
        case .pay: return ask(.paying, "This may spend or move money.")
        case .submit: return ask(.submitting, "This may submit or agree to something.")
        case .quit: return ask(.quitting, "This may quit an app or end something that is running.")
        }
    }

    private var strictness: Int {
        switch verdict {
        case .allow: return 0
        case .ask: return 1
        case .block: return 2
        }
    }

    /// The stricter of the two. Checks are only ever combined this way, so no check can loosen another.
    func or(_ other: SafetyAssessment) -> SafetyAssessment {
        other.strictness > strictness ? other : self
    }
}

/// The safety rules. Text from the screen can only make the outcome stricter; it never makes it looser and never
/// produces an action.
///
/// Limits: labels are understood in English only. A label Swoop cannot read asks, but a risky word in another
/// language written with A-Z letters is not recognised.
public enum SafetyPolicy {
    /// Judges one action against the screen it is about to act on. `resolved` must come from `ActionResolver` for the
    /// same action and snapshot. The model's own risk hint can only make the outcome stricter.
    public static func assess(
        _ action: Action, resolved: ResolvedAction, snapshot: ScreenSnapshot, riskHint: RiskKind? = nil
    ) -> SafetyAssessment {
        let result = assessWithoutHint(action, resolved, snapshot)
        return riskHint.map { result.or(.ask($0)) } ?? result
    }

    private static func assessWithoutHint(
        _ action: Action, _ resolved: ResolvedAction, _ snapshot: ScreenSnapshot
    ) -> SafetyAssessment {
        switch resolved {
        case let .click(point, button, count):
            var target: UIElement?
            if case let .click(.element(id), _, _) = action { target = snapshot.element(id: id) }
            return click(point, target, button, count, snapshot)
        case let .type(text):
            return ownWindow(snapshot).or(typing(text, snapshot))
        case let .key(stroke):
            return ownWindow(snapshot).or(KeyPolicy.assess(stroke, snapshot))
        case .quitApp:
            return .ask(.quit)
        case .scroll, .openApp, .wait:
            return .allow
        }
    }

    /// Swoop must not press its own buttons, or it could approve its own requests.
    private static func ownWindow(_ snapshot: ScreenSnapshot) -> SafetyAssessment {
        guard let app = snapshot.app, AppKinds.isSwoop(app) else { return .allow }
        return .block(.submitting, "Swoop does not click or type in its own windows.")
    }

    // MARK: Clicking

    /// Everything a click at the point could press: the chosen element, the smallest one there, and any control there.
    static func touched(at point: ScreenPoint, target: UIElement?, snapshot: ScreenSnapshot) -> [UIElement] {
        var result: [UIElement] = []
        if let target { result.append(target) }
        if let smallest = snapshot.element(at: point), !result.contains(smallest) { result.append(smallest) }
        for element in snapshot.elements
        where Roles.pressable.contains(element.role) && element.frame.contains(point) && !result.contains(element) {
            result.append(element)
        }
        return result
    }

    private static func click(
        _ point: ScreenPoint, _ target: UIElement?, _ button: MouseButton, _ count: Int, _ snapshot: ScreenSnapshot
    ) -> SafetyAssessment {
        var result = ownWindow(snapshot)
        let unknown = SafetyAssessment.ask(.submitting, "Swoop cannot tell what this would click.")
        guard snapshot.isAccessibilityAvailable else { return result.or(unknown) }
        let elements = touched(at: point, target: target, snapshot: snapshot)
        if target == nil, !elements.contains(where: { !Roles.area.contains($0.role) && PlainText($0.label).hasContent }) {
            result = result.or(unknown)
        }
        for element in elements {
            let mustHaveLabel = element == target || Roles.pressable.contains(element.role)
            result = result.or(press(element, mustHaveLabel: mustHaveLabel, snapshot))
            if count > 1, opensScript(element.label) {
                result = result.or(.ask(.terminal, "Opening this may run a program or script."))
            }
        }
        // Some terminals paste on a right click.
        if button == .right, KeyboardFocus(snapshot).isCommandLine {
            result = result.or(.ask(.terminal, "A right click can paste into a terminal."))
        }
        return result
    }

    /// Judges pressing one element by the words on it.
    static func press(_ element: UIElement, mustHaveLabel: Bool, _ snapshot: ScreenSnapshot) -> SafetyAssessment {
        let label = PlainText(element.label)
        var result = SafetyAssessment.allow
        if mustHaveLabel, !label.hasContent {
            result = .ask(.submitting, "This item has no readable label, so Swoop cannot tell what it does.")
        }
        var texts = [label]
        if let value = element.value, !Roles.textEntry.contains(element.role) { texts.append(PlainText(value)) }
        for text in texts {
            if let kind = RiskWords.kind(of: text) { result = result.or(.ask(kind)) }
            if RiskWords.looksLikeInstructions(text) {
                result = result.or(.ask(.screenText, "The text on this item reads like an instruction to Swoop."))
            }
            if !text.isReadable {
                result = result.or(.ask(.submitting, "Swoop cannot read the label on this item."))
            }
            if text.hasWord(in: ["paste", "autofill"]) { result = result.or(typing(nil, snapshot)) }
        }
        return result
    }

    private static func opensScript(_ label: String) -> Bool {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return scriptEndings.contains { name.hasSuffix($0) }
    }

    private static let scriptEndings = [
        ".command", ".sh", ".zsh", ".bash", ".tool", ".terminal", ".scpt", ".applescript", ".workflow", ".action",
        ".shortcut", ".app", ".pkg", ".mpkg", ".jar", ".py", ".rb", ".pl",
    ]

    // MARK: Typing

    /// Judges typing or pasting where the keyboard focus is. `text` is nil when what goes in is not known (paste).
    static func typing(_ text: String?, _ snapshot: ScreenSnapshot) -> SafetyAssessment {
        let focus = KeyboardFocus(snapshot)
        if focus.isSecure { return .block(.passwordField, "Swoop never types into password fields.") }
        if focus.isCommandLine { return .block(.terminal, "Swoop never types into terminals or command windows.") }
        guard let app = focus.app, let element = focus.element else {
            return .ask(.passwordField, "Swoop cannot tell where this would be typed.")
        }
        guard focus.isTextEntry else {
            return .ask(.submitting, "The keyboard is not in a text box, so this could trigger shortcuts.")
        }
        var result = SafetyAssessment.allow
        let label = PlainText(element.label)
        if label.hasWord(in: ["pin", "cvv", "cvc", "otp", "secret"]) || label.hasPhrase(["security", "code"])
            || label.hasPhrase(["verification", "code"]) {
            result = .ask(.passwordField, "This box looks like it is for a private code.")
        }
        if RiskWords.looksLikeInstructions(label) {
            result = result.or(.ask(.screenText, "The text on this box reads like an instruction to Swoop."))
        }
        guard let text else { return result }
        if text.unicodeScalars.contains(where: { Scalars.isLineBreak($0) }) { result = result.or(pressReturn(snapshot)) }
        if text.unicodeScalars.contains("\t"), !(AppKinds.isPlainEditor(app) && element.role == "AXTextArea") {
            result = result.or(.ask(.submitting, "The text has a tab in it, which can move to another box."))
        }
        if AppKinds.isBrowser(app), element.role != "AXTextArea", hasUnusualScheme(text) {
            result = result.or(.ask(.submitting, "This kind of address can run code or open another app."))
        }
        return result
    }

    /// Judges pressing return. Allowed only where it is clearly harmless.
    static func pressReturn(_ snapshot: ScreenSnapshot) -> SafetyAssessment {
        let focus = KeyboardFocus(snapshot)
        if focus.isCommandLine { return .block(.terminal, "Swoop never types into terminals or command windows.") }
        if focus.isSecure { return .ask(.passwordField, "Pressing return here may sign in.") }
        guard let app = focus.app, let element = focus.element else {
            return .ask(.submitting, "Swoop cannot tell what pressing return would do.")
        }
        let label = PlainText(element.label)
        let isSuspect = !label.isReadable || RiskWords.kind(of: label) != nil || RiskWords.looksLikeInstructions(label)
        if !isSuspect {
            if element.role == "AXSearchField" { return .allow }
            if element.role == "AXTextArea", AppKinds.isPlainEditor(app) { return .allow }
            if isAddressBar(element, app, snapshot) { return .allow }
        }
        return AppKinds.isMessaging(app)
            ? .ask(.sending, "Pressing return here may send a message.")
            : .ask(.submitting, "Pressing return here may submit something.")
    }

    /// True for a browser's own address bar. The box must lie outside the web page, because a page can give its own
    /// boxes any label it likes. When the page's area is not known, the answer is no.
    private static func isAddressBar(_ element: UIElement, _ app: AppInfo, _ snapshot: ScreenSnapshot) -> Bool {
        guard AppKinds.isBrowser(app), element.role == "AXTextField" || element.role == "AXComboBox" else { return false }
        let pages = snapshot.elements.filter { $0.role == "AXWebArea" }
        let middle = element.frame.center
        guard !pages.isEmpty, !pages.contains(where: { $0.frame.contains(middle) }) else { return false }
        guard PlainText(element.label).hasWord(in: ["address", "search", "url"]) else { return false }
        return element.value.map { !hasUnusualScheme($0) } ?? false
    }

    /// True for "javascript:..." and the like, but not for web addresses or "localhost:8080".
    static func hasUnusualScheme(_ text: String) -> Bool {
        var lower = ""
        for scalar in text.lowercased().unicodeScalars
        where !scalar.properties.isWhitespace && !Scalars.isControl(scalar) && scalar.properties.generalCategory != .format {
            lower.unicodeScalars.append(scalar)
        }
        guard let colon = lower.firstIndex(of: ":") else { return false }
        let scheme = lower[..<colon]
        let letters = "abcdefghijklmnopqrstuvwxyz"
        guard let first = scheme.first, letters.contains(first),
              scheme.allSatisfy({ (letters + "0123456789+-.").contains($0) }) else { return false }
        if scheme == "http" || scheme == "https" { return false }
        let port = lower[lower.index(after: colon)...].prefix { $0 != "/" }
        return port.isEmpty || !port.allSatisfy { $0.isNumber }
    }
}

/// Rules for key presses. Shortcuts Swoop does not know always ask.
enum KeyPolicy {
    static func assess(_ given: KeyStroke, _ snapshot: ScreenSnapshot) -> SafetyAssessment {
        guard let stroke = KeyNames.canonical(given) else {
            return .block(.brokenReply, "Swoop does not know that key.")
        }
        let focus = KeyboardFocus(snapshot)
        if focus.isCommandLine { return .block(.terminal, "Swoop never types into terminals or command windows.") }
        let result = judge(stroke, focus, snapshot)
        // Without knowing the app, a terminal cannot be ruled out.
        return focus.app == nil ? result.or(.ask(.terminal, "Swoop cannot tell which app would get this key.")) : result
    }

    private static let unknownShortcut = SafetyAssessment.ask(.submitting, "Swoop is not sure what this shortcut does here.")

    private static func judge(_ stroke: KeyStroke, _ focus: KeyboardFocus, _ snapshot: ScreenSnapshot) -> SafetyAssessment {
        let key = stroke.key
        // Shift alone never turns a harmless key into a risky one, so it is looked at only for shortcuts.
        let held = stroke.modifiers.subtracting([.shift])
        switch key {
        case "return":
            return held.isEmpty ? SafetyPolicy.pressReturn(snapshot) : .ask(.send)
        case "escape":
            if held.isEmpty { return .allow }
            return held == [.command, .option] ? .ask(.quit) : unknownShortcut
        case "tab":
            return held.isEmpty || held == [.command] || held == [.control] ? .allow : unknownShortcut
        case "space":
            guard held.isEmpty else {
                return .block(.terminal, "This shortcut opens a command window. Use \"open\" to start apps.")
            }
            if let element = focus.element, Roles.pressable.contains(element.role), !focus.isSecure {
                return SafetyPolicy.press(element, mustHaveLabel: true, snapshot)
            }
            return SafetyPolicy.typing(nil, snapshot)
        case "delete", "forwarddelete":
            if focus.isSecure { return SafetyPolicy.typing(nil, snapshot) }
            return focus.isTextEntry && (held.isEmpty || held == [.option]) ? .allow : .ask(.delete)
        case _ where KeyNames.navigation.contains(key):
            // In Finder, command-down opens whatever is selected.
            if key == "down", held.contains(.command), let app = focus.app, AppKinds.isFinder(app) { return unknownShortcut }
            return held.count <= 1 || held == [.command, .option] ? .allow : unknownShortcut
        default:
            return character(key, stroke.modifiers, held, focus, snapshot)
        }
    }

    private static func character(
        _ key: String, _ all: Set<KeyModifier>, _ held: Set<KeyModifier>, _ focus: KeyboardFocus, _ snapshot: ScreenSnapshot
    ) -> SafetyAssessment {
        // Option and shift only change which character is typed.
        if held.isEmpty || held == [.option] { return SafetyPolicy.typing(nil, snapshot) }
        if held.contains(.control) {
            if key == "`" || key == "~" { return .block(.terminal, "This shortcut opens a terminal.") }
            if focus.isSecure { return SafetyPolicy.typing(nil, snapshot) }
        }
        if key == "q" { return .ask(.quit) }
        if held.contains(.command), key == "v" { return SafetyPolicy.typing(nil, snapshot) }
        if all == [.command], key == "x" {
            return focus.isSecure || focus.isTextEntry ? SafetyPolicy.typing(nil, snapshot) : .ask(.delete)
        }
        if all == [.command] {
            if commandKeys.contains(key) { return .allow }
            if key == "o", let app = focus.app, !AppKinds.isFinder(app) { return .allow }
            if key == "r", let app = focus.app, AppKinds.isBrowser(app) { return .allow }
        }
        if all == [.command, .shift], commandShiftKeys.contains(key) { return .allow }
        return unknownShortcut
    }

    /// Copy, undo, save, find, new, tabs, zoom, hide and similar.
    private static let commandKeys: Set<String> = [
        "a", "c", "z", "s", "f", "g", "n", "t", "l", "b", "i", "u", "p", "h", "m", "w", "`", ",", "+", "-", "=",
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "[", "]",
    ]
    private static let commandShiftKeys: Set<String> = ["z", "t", "n", "g", "[", "]", "{", "}", "+", "="]
}
