import Foundation

/// A modifier key that can be held with a key press.
public enum KeyModifier: String, CaseIterable, Sendable {
    case command
    case shift
    case option
    case control

    /// The name used in the "keys" field of a command, such as "cmd" in "cmd+s".
    public var wireName: String {
        switch self {
        case .command: return "cmd"
        case .shift: return "shift"
        case .option: return "option"
        case .control: return "ctrl"
        }
    }
}

/// A key press with optional modifiers.
public struct KeyStroke: Equatable, Sendable {
    /// Every key that has a name rather than a single character.
    public static let namedKeys = [
        "return", "tab", "escape", "delete", "forwarddelete", "space", "left", "right", "up", "down",
        "home", "end", "pageup", "pagedown",
    ]

    /// Lowercase: a single character, or one of `namedKeys`.
    public var key: String
    /// Modifiers held during the press.
    public var modifiers: Set<KeyModifier>

    public init(key: String, modifiers: Set<KeyModifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// Direction for a scroll.
public enum ScrollDirection: String, CaseIterable, Sendable {
    case up
    case down
    case left
    case right
}

/// Which mouse button to use.
public enum MouseButton: String, Sendable {
    case left
    case right
}

/// Where a click or scroll should land, before it is resolved to a screen point.
///
/// A target only means something for the snapshot or image the model was looking at when it replied. Element ids are
/// given out again for each snapshot, and pixels depend on the size and place of one image. Resolve a target against
/// that same snapshot or image, never a newer one, and reject the action if the screen has changed since.
public enum ClickTarget: Equatable, Sendable {
    /// An element from the last element list sent to the model.
    case element(id: Int)
    /// A pixel in the last image sent to the model, with the text the model says is there. The safety check needs the
    /// label because the element list may be missing. A command with "x" and "y" but no label, or a blank one, is broken.
    case imagePoint(x: Double, y: Double, label: String)
}

/// An action as requested by the model, not yet resolved to screen coordinates.
/// An action outside `TaskLimits` is broken: reject it, do not clamp it.
public enum Action: Equatable, Sendable {
    /// `count` is 1 or 2, see `TaskLimits.clickCounts`.
    case click(target: ClickTarget, button: MouseButton, count: Int)
    /// A line break in the text presses Return, which can submit a form or send a message. See `pressesReturn`.
    case type(text: String)
    case key(KeyStroke)
    /// `amount` is in steps of about three lines, see `TaskLimits.scrollSteps`. Without a target, scrolls at the pointer.
    case scroll(direction: ScrollDirection, amount: Int, target: ClickTarget?)
    case openApp(name: String)
    case quitApp(name: String)
    /// See `TaskLimits.waitSeconds`.
    case wait(seconds: Double)

    /// True when the action presses Return, as a key or as a line break inside typed text.
    /// Both need the same safety check.
    public var pressesReturn: Bool {
        switch self {
        case .key(let stroke):
            return stroke.key == "return"
        case .type(let text):
            return text.unicodeScalars.contains { CharacterSet.newlines.contains($0) }
        case .click, .scroll, .openApp, .quitApp, .wait:
            return false
        }
    }
}

/// An action ready to perform.
public enum ResolvedAction: Equatable, Sendable {
    case click(at: ScreenPoint, button: MouseButton, count: Int)
    case type(text: String)
    case key(KeyStroke)
    case scroll(direction: ScrollDirection, amount: Int, at: ScreenPoint?)
    case openApp(name: String)
    case quitApp(name: String)
    case wait(seconds: Double)
}

/// One command read from the model.
public enum ModelCommand: Equatable, Sendable {
    /// An action, with the kind of risk the model said it carries, if any.
    /// The hint can only add caution: it may turn "allow" into "ask", and must never loosen a verdict.
    /// `nil` means the "risk" field was absent. A "risk" that is not a `RiskKind` makes the command broken; never read
    /// it as `nil`.
    case action(Action, riskHint: RiskKind?)
    /// Ask for a fresh look at the screen.
    case look
    /// Speak or show a short answer to the user.
    case say(String)
    /// The task is finished.
    case done(String?)
    /// Ask for a stronger model.
    case escalate(reason: String)
}

/// Kinds of action that need the user's say-so.
public enum RiskKind: String, CaseIterable, Sendable {
    case send
    case delete
    case pay
    case submit
    case quit
}

/// The outcome of a safety check.
public enum SafetyVerdict: Equatable, Sendable {
    /// Run the action.
    case allow
    /// Stop and ask the user first.
    case ask(rule: SafetyRule, reason: String)
    /// Never run the action.
    case block(rule: SafetyRule, reason: String)
}

/// Names of the safety rules, used in verdicts, tests and logs.
/// `.github/safety-rules.txt` holds the same list; a test keeps the two equal.
public enum SafetyRule: String, CaseIterable, Sendable {
    case passwordField
    case terminal
    case sending
    case deleting
    case paying
    case submitting
    case quitting
    case screenText
    case stepLimit
    case brokenReply
    case doubleEscape
    case userInput
    case practiceMode
    case secureInput
}

/// Limits applied to a task and to each action in it. A value outside a range is rejected, not clamped.
public enum TaskLimits {
    /// Maximum number of actions in one task.
    public static let maxSteps = 40
    /// Clicks in one click action.
    public static let clickCounts = 1...2
    /// Steps in one scroll. One step is about three lines.
    public static let scrollSteps = 1...20
    /// Seconds in one wait. Not-a-number is outside the range.
    public static let waitSeconds = 0.0...10.0
    /// Longest text in one type action, in characters.
    public static let maxTypedCharacters = 5_000
}
