import Foundation
import SwoopShared

extension SafetyVerdict {
    /// The rule that fired, or nil when the action is allowed.
    public var rule: SafetyRule? {
        switch self {
        case .allow: return nil
        case let .ask(rule, _), let .block(rule, _): return rule
        }
    }

    static func risky(_ kind: RiskKind) -> SafetyVerdict {
        switch kind {
        case .send: return .ask(rule: .sending, reason: "This may send or share something.")
        case .delete: return .ask(rule: .deleting, reason: "This may delete or discard something.")
        case .pay: return .ask(rule: .paying, reason: "This may spend or move money.")
        case .submit: return .ask(rule: .submitting, reason: "This may submit or agree to something.")
        case .quit: return .ask(rule: .quitting, reason: "This may quit an app or end something that is running.")
        }
    }

    private var strictness: Int {
        switch self {
        case .allow: return 0
        case .ask: return 1
        case .block: return 2
        }
    }

    /// The stricter of the two. Checks are only ever combined this way, so no check can loosen another.
    func or(_ other: SafetyVerdict) -> SafetyVerdict {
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
    ) -> SafetyVerdict {
        let result = assessWithoutHint(action, resolved, snapshot)
        return riskHint.map { result.or(.risky($0)) } ?? result
    }

    private static func assessWithoutHint(
        _ action: Action, _ resolved: ResolvedAction, _ snapshot: ScreenSnapshot
    ) -> SafetyVerdict {
        switch resolved {
        case let .click(point, button, count):
            var result = click(point, action.target.flatMap { $0.element(in: snapshot) }, button, count, snapshot)
            if case let .imagePoint(_, _, label)? = action.target { result = result.or(modelLabel(label)) }
            return result
        case let .type(text):
            return ownWindow(snapshot).or(typing(text, snapshot))
        case let .key(stroke):
            return ownWindow(snapshot).or(KeyPolicy.assess(stroke, snapshot))
        case .quitApp:
            return .risky(.quit)
        case .scroll, .openApp, .wait:
            return .allow
        }
    }

    /// Swoop must not press its own buttons, or it could approve its own requests.
    private static func ownWindow(_ snapshot: ScreenSnapshot) -> SafetyVerdict {
        guard let app = snapshot.app, AppKinds.isSwoop(app) else { return .allow }
        return .block(rule: .submitting, reason: "Swoop does not click or type in its own windows.")
    }

    /// Asks when part of the screen could not be read, because then finding nothing risky proves nothing.
    static func unread(_ snapshot: ScreenSnapshot, _ rule: SafetyRule) -> SafetyVerdict {
        snapshot.isComplete ? .allow : .ask(rule: rule, reason: "Swoop could not read all of the screen.")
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
    ) -> SafetyVerdict {
        var result = ownWindow(snapshot)
        let unknown = SafetyVerdict.ask(rule: .submitting, reason: "Swoop cannot tell what this would click.")
        guard snapshot.isAccessibilityAvailable else { return result.or(unknown) }
        let elements = touched(at: point, target: target, snapshot: snapshot)
        if target == nil, !elements.contains(where: { !Roles.area.contains($0.role) && PlainText($0.label).hasContent }) {
            result = result.or(unknown)
        }
        for element in elements {
            let mustHaveLabel = element == target || Roles.pressable.contains(element.role)
            result = result.or(press(element, mustHaveLabel: mustHaveLabel, snapshot))
            if count > 1, opensScript(element.label) {
                result = result.or(.ask(rule: .terminal, reason: "Opening this may run a program or script."))
            }
        }
        if snapshot.hasSecureElement(at: point) {
            result = result.or(.ask(rule: .passwordField, reason: "This would click into a password field."))
        }
        // Some terminals paste on a right click.
        if button == .right, KeyboardFocus(snapshot).isCommandLine {
            result = result.or(.ask(rule: .terminal, reason: "A right click can paste into a terminal."))
        }
        return result.or(unread(snapshot, .submitting))
    }

    /// Judges pressing one element by the words on it.
    static func press(_ element: UIElement, mustHaveLabel: Bool, _ snapshot: ScreenSnapshot) -> SafetyVerdict {
        let label = PlainText(element.label)
        var result = SafetyVerdict.allow
        if mustHaveLabel, !label.hasContent {
            result = .ask(rule: .submitting, reason: "This item has no readable label, so Swoop cannot tell what it does.")
        }
        var texts = [label]
        if let value = element.value, !Roles.textEntry.contains(element.role) { texts.append(PlainText(value)) }
        for text in texts {
            if let kind = RiskWords.kind(of: text) { result = result.or(.risky(kind)) }
            if RiskWords.looksLikeInstructions(text) {
                result = result.or(.ask(rule: .screenText, reason: "The text on this item reads like an instruction to Swoop."))
            }
            if !text.isReadable {
                result = result.or(.ask(rule: .submitting, reason: "Swoop cannot read the label on this item."))
            }
            if text.hasWord(in: ["paste", "autofill"]) { result = result.or(typing(nil, snapshot)) }
        }
        return result
    }

    /// The model's own word for what is at a point in the image. It can raise a doubt but never settle one.
    private static func modelLabel(_ label: String) -> SafetyVerdict {
        let text = PlainText(label)
        if let kind = RiskWords.kind(of: text) { return .risky(kind) }
        return text.hasContent && text.isReadable
            ? .allow : .ask(rule: .submitting, reason: "Swoop cannot tell what this would click.")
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
    static func typing(_ text: String?, _ snapshot: ScreenSnapshot) -> SafetyVerdict {
        let focus = KeyboardFocus(snapshot)
        if focus.isSecure { return .block(rule: .passwordField, reason: "Swoop never types into password fields.") }
        if focus.isCommandLine { return .block(rule: .terminal, reason: "Swoop never types into terminals or command windows.") }
        guard let app = focus.app, let element = focus.element else {
            return .ask(rule: .passwordField, reason: "Swoop cannot tell where this would be typed.")
        }
        guard focus.isTextEntry else {
            return .ask(rule: .submitting, reason: "The keyboard is not in a text box, so this could trigger shortcuts.")
        }
        var result = SafetyVerdict.allow
        let label = PlainText(element.label)
        if label.hasWord(in: ["pin", "cvv", "cvc", "otp", "secret"]) || label.hasPhrase(["security", "code"])
            || label.hasPhrase(["verification", "code"]) {
            result = .ask(rule: .passwordField, reason: "This box looks like it is for a private code.")
        }
        if RiskWords.looksLikeInstructions(label) {
            result = result.or(.ask(rule: .screenText, reason: "The text on this box reads like an instruction to Swoop."))
        }
        result = result.or(unread(snapshot, .passwordField))
        guard let text else { return result }
        if Action.type(text: text).pressesReturn { result = result.or(pressReturn(snapshot)) }
        if text.unicodeScalars.contains("\t"), !(AppKinds.isPlainEditor(app) && element.role == "AXTextArea") {
            result = result.or(.ask(rule: .submitting, reason: "The text has a tab in it, which can move to another box."))
        }
        if AppKinds.isBrowser(app), element.role != "AXTextArea", hasUnusualScheme(text) {
            result = result.or(.ask(rule: .submitting, reason: "This kind of address can run code or open another app."))
        }
        return result
    }

    /// Judges pressing return. Allowed only where it is clearly harmless.
    static func pressReturn(_ snapshot: ScreenSnapshot) -> SafetyVerdict {
        let focus = KeyboardFocus(snapshot)
        if focus.isCommandLine { return .block(rule: .terminal, reason: "Swoop never types into terminals or command windows.") }
        if focus.isSecure { return .ask(rule: .passwordField, reason: "Pressing return here may sign in.") }
        guard let app = focus.app, let element = focus.element else {
            return .ask(rule: .submitting, reason: "Swoop cannot tell what pressing return would do.")
        }
        let label = PlainText(element.label)
        let isSuspect = !label.isReadable || RiskWords.kind(of: label) != nil || RiskWords.looksLikeInstructions(label)
        if !isSuspect, snapshot.isComplete {
            if element.role == "AXSearchField" { return .allow }
            if element.role == "AXTextArea", AppKinds.isPlainEditor(app) { return .allow }
            if isAddressBar(element, app, snapshot) { return .allow }
        }
        return AppKinds.isMessaging(app)
            ? .ask(rule: .sending, reason: "Pressing return here may send a message.")
            : .ask(rule: .submitting, reason: "Pressing return here may submit something.")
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
    static func assess(_ given: KeyStroke, _ snapshot: ScreenSnapshot) -> SafetyVerdict {
        guard let stroke = KeyNames.canonical(given) else {
            return .block(rule: .brokenReply, reason: "Swoop does not know that key.")
        }
        let focus = KeyboardFocus(snapshot)
        if focus.isCommandLine { return .block(rule: .terminal, reason: "Swoop never types into terminals or command windows.") }
        let result = judge(stroke, focus, snapshot)
        // Without knowing the app, a terminal cannot be ruled out.
        return focus.app == nil ? result.or(.ask(rule: .terminal, reason: "Swoop cannot tell which app would get this key.")) : result
    }

    private static let unknownShortcut = SafetyVerdict.ask(rule: .submitting, reason: "Swoop is not sure what this shortcut does here.")

    private static func judge(_ stroke: KeyStroke, _ focus: KeyboardFocus, _ snapshot: ScreenSnapshot) -> SafetyVerdict {
        let key = stroke.key
        // Shift alone never turns a harmless key into a risky one, so it is looked at only for shortcuts.
        let held = stroke.modifiers.subtracting([.shift])
        switch key {
        case "return":
            return held.isEmpty ? SafetyPolicy.pressReturn(snapshot) : .risky(.send)
        case "escape":
            if held.isEmpty { return .allow }
            return held == [.command, .option] ? .risky(.quit) : unknownShortcut
        case "tab":
            return held.isEmpty || held == [.command] || held == [.control] ? .allow : unknownShortcut
        case "space":
            // Spotlight and other launchers, and Swoop's own talk key (control-shift-space).
            guard held.isEmpty else {
                return .block(rule: .terminal, reason: "This shortcut opens a command window or starts listening. Use \"open\" to start apps.")
            }
            if let element = focus.element, Roles.pressable.contains(element.role), !focus.isSecure {
                return SafetyPolicy.press(element, mustHaveLabel: true, snapshot).or(SafetyPolicy.unread(snapshot, .submitting))
            }
            return SafetyPolicy.typing(nil, snapshot)
        case "delete", "forwarddelete":
            if focus.isSecure { return SafetyPolicy.typing(nil, snapshot) }
            return focus.isTextEntry && (held.isEmpty || held == [.option])
                ? SafetyPolicy.unread(snapshot, .deleting) : .risky(.delete)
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
    ) -> SafetyVerdict {
        // Option and shift only change which character is typed.
        if held.isEmpty || held == [.option] { return SafetyPolicy.typing(nil, snapshot) }
        if held.contains(.control) {
            if key == "`" || key == "~" { return .block(rule: .terminal, reason: "This shortcut opens a terminal.") }
            if focus.isSecure { return SafetyPolicy.typing(nil, snapshot) }
        }
        if key == "q" { return .risky(.quit) }
        if held.contains(.command), key == "v" { return SafetyPolicy.typing(nil, snapshot) }
        if all == [.command], key == "x" {
            return focus.isSecure || focus.isTextEntry ? SafetyPolicy.typing(nil, snapshot) : .risky(.delete)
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
