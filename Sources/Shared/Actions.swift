import Foundation

/// A modifier key that can be held with a key press.
public enum KeyModifier: String, CaseIterable, Sendable {
    case command
    case shift
    case option
    case control
}

/// A key press with optional modifiers.
public struct KeyStroke: Equatable, Sendable {
    /// Lowercase: a single character, or one of "return", "tab", "escape", "delete", "forwarddelete", "space", "left", "right", "up", "down", "home", "end", "pageup", "pagedown".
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

/// Where a click should land, before it is resolved to a screen point.
public enum ClickTarget: Equatable, Sendable {
    /// An element from the snapshot's element list.
    case element(id: Int)
    /// A pixel in the last image sent to the model.
    case imagePoint(x: Double, y: Double)
}

/// An action as requested by the model, not yet resolved to screen coordinates.
public enum Action: Equatable, Sendable {
    case click(target: ClickTarget, button: MouseButton, count: Int)
    case type(text: String)
    case key(KeyStroke)
    case scroll(direction: ScrollDirection, amount: Int, target: ClickTarget?)
    case openApp(name: String)
    case quitApp(name: String)
    case wait(seconds: Double)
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
    case ask(reason: String)
    /// Never run the action.
    case block(reason: String)
}

/// Names of the safety rules, used in tests and logs.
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

/// Limits applied to a single task.
public enum TaskLimits {
    /// Maximum number of actions in one task.
    public static let maxSteps = 40
}
