import Foundation
import SwoopShared

/// Counts the steps of one task. There is no way to refill it; start a new one for a new task.
public struct TaskBudget: Equatable, Sendable {
    public private(set) var used = 0
    public let limit: Int

    /// The limit can be lowered but never raised above `TaskLimits.maxSteps`.
    public init(limit: Int = TaskLimits.maxSteps) {
        self.limit = min(max(limit, 0), TaskLimits.maxSteps)
    }

    public var remaining: Int { limit - used }

    /// Takes one step. False when none are left.
    mutating func take() -> Bool {
        guard used < limit else { return false }
        used += 1
        return true
    }
}

/// What the task loop must do next.
public enum StepDecision: Equatable, Sendable {
    /// Perform exactly this action now.
    case run(ResolvedAction)
    /// Show the question. Perform nothing until `StepGate.confirm` returns `run`. The action is only for the marker.
    case needsConfirmation(ConfirmationRequest, ResolvedAction)
    /// Do not perform it.
    case refused(reason: String)
    /// The task has used all its steps. Stop the task.
    case budgetExhausted
    /// The command does nothing to the screen: look, say, done or escalate.
    case notAnAction(ModelCommand)
}

/// The one door every action goes through, whether it came from the model or from an instant command.
///
/// Make one gate per task, and perform only what `run` holds. Every action checked uses one step, including refused
/// ones, so a task cannot go round in circles.
///
/// Two snapshots matter. `seen` is the one sent to the model for this reply (with `image`): element numbers and pixels
/// only mean something there. `now` is taken right before the call: safety is judged on it, and a click or scroll runs
/// only if the same thing is still in the same place.
public struct StepGate: Sendable {
    public private(set) var budget: TaskBudget
    /// The rule behind the last refusal or question, for logs. Nil when no rule was involved.
    public private(set) var lastRule: SafetyRule?
    private var pending: Pending?

    private static let changed = "The screen has changed, so nothing was done."

    public init(budget: TaskBudget = TaskBudget()) {
        self.budget = budget
    }

    /// Checks a command from the model.
    public mutating func check(
        _ command: ModelCommand, seen: ScreenSnapshot, image: ScreenImage?, now: ScreenSnapshot
    ) -> StepDecision {
        guard case let .action(action, hint) = command else {
            pending = nil
            lastRule = nil
            return .notAnAction(command)
        }
        return check(action, riskHint: hint, seen: seen, image: image, now: now)
    }

    /// Checks an instant command, which never names a place on the screen.
    public mutating func check(instant action: Action, now: ScreenSnapshot) -> StepDecision {
        check(action, riskHint: nil, seen: nil, image: nil, now: now)
    }

    private mutating func check(
        _ given: Action, riskHint: RiskKind?, seen: ScreenSnapshot?, image: ScreenImage?, now: ScreenSnapshot
    ) -> StepDecision {
        pending = nil
        lastRule = nil
        guard budget.take() else {
            lastRule = .stepLimit
            return .budgetExhausted
        }
        guard var action = ActionLimits.checked(given), action.target == nil || seen != nil else {
            return refuse(.brokenReply, "That command is not valid.")
        }
        var resolved: ResolvedAction
        switch ActionResolver.resolve(action, snapshot: seen ?? now, image: image) {
        case let .failure(failure): return refuse(.brokenReply, failure.reason)
        case let .success(value): resolved = value
        }
        if action.target != nil, let seen {
            guard let current = Self.refind(action, resolved, from: Scene(action, resolved, seen), in: now) else {
                return refuse(nil, Self.changed)
            }
            (action, resolved) = current
        }
        let verdict = SafetyPolicy.assess(action, resolved: resolved, snapshot: now, riskHint: riskHint)
        switch verdict {
        case .allow:
            return .run(resolved)
        case let .block(rule, reason):
            return refuse(rule, reason)
        case let .ask(rule, reason):
            lastRule = rule
            let request = ConfirmationRequest(
                title: ActionDescriber.describe(action, snapshot: now) + "?",
                detail: detail(reason, action),
                confirmLabel: Self.confirmLabel(rule)
            )
            pending = Pending(
                id: request.id, action: action, resolved: resolved, riskHint: riskHint, rule: rule,
                scene: Scene(action, resolved, now)
            )
            return .needsConfirmation(request, resolved)
        }
    }

    /// Call with the user's answer and a fresh snapshot. Runs the action only if the answer is yes, the question is the
    /// latest one, and the front app and the target are still what they were when it was asked. Each question works once.
    public mutating func confirm(_ id: UUID, approved: Bool, now: ScreenSnapshot) -> StepDecision {
        guard let asked = pending, asked.id == id else { return .refused(reason: "That question is no longer open.") }
        pending = nil
        lastRule = asked.rule
        guard approved else { return .refused(reason: "You said no.") }
        guard let (action, resolved) = Self.refind(asked.action, asked.resolved, from: asked.scene, in: now) else {
            return .refused(reason: Self.changed)
        }
        let verdict = SafetyPolicy.assess(action, resolved: resolved, snapshot: now, riskHint: asked.riskHint)
        switch verdict {
        case .allow:
            return .run(resolved)
        case let .ask(rule, _):
            // The user agreed to one kind of risk, not to a new one.
            return rule == asked.rule ? .run(resolved) : .refused(reason: Self.changed)
        case let .block(rule, reason):
            return refuse(rule, reason)
        }
    }

    /// The same action on the screen as it is now, or nil when the front app or the target is no longer the same.
    private static func refind(
        _ action: Action, _ resolved: ResolvedAction, from scene: Scene, in now: ScreenSnapshot
    ) -> (Action, ResolvedAction)? {
        var action = action
        var resolved = resolved
        if case .element? = action.target {
            // Numbers are given out again for each snapshot, so find the element by what it is and where it is.
            guard let old = scene.target, let same = now.elements.first(where: { Scene.isSame($0, old) }) else { return nil }
            action = action.aimed(at: same.id)
            guard case let .success(value) = ActionResolver.resolve(action, snapshot: now, image: nil) else { return nil }
            resolved = value
        }
        return scene.matches(Scene(action, resolved, now)) ? (action, resolved) : nil
    }

    private mutating func refuse(_ rule: SafetyRule?, _ reason: String) -> StepDecision {
        lastRule = rule
        return .refused(reason: reason)
    }

    private func detail(_ reason: String, _ action: Action) -> String {
        guard case let .type(text) = action else { return reason }
        var notes = [reason]
        if action.pressesReturn { notes.append("The text has line breaks, which count as pressing return.") }
        if text.contains("\t") { notes.append("The text has tabs, so part of it may go into another box.") }
        return notes.joined(separator: " ")
    }

    private static func confirmLabel(_ rule: SafetyRule) -> String {
        switch rule {
        case .sending: return "Send"
        case .deleting: return "Delete"
        case .paying: return "Pay"
        case .quitting: return "Quit"
        default: return "Continue"
        }
    }

    private struct Pending: Sendable {
        let id: UUID
        let action: Action
        let resolved: ResolvedAction
        let riskHint: RiskKind?
        let rule: SafetyRule
        let scene: Scene
    }

    /// What the user was looking at when asked.
    private struct Scene: Sendable {
        let app: AppInfo?
        let windowTitle: String?
        let isAccessibilityAvailable: Bool
        let target: UIElement?
        /// What a click would press, or what has the keyboard focus.
        let elements: [UIElement]
        /// False for actions that do not depend on what is in front, such as quitting an app by name.
        let needsApp: Bool
        /// True when the window's title is needed to notice a change.
        let needsTitle: Bool

        init(_ action: Action, _ resolved: ResolvedAction, _ snapshot: ScreenSnapshot) {
            app = snapshot.app
            windowTitle = snapshot.windowTitle
            isAccessibilityAvailable = snapshot.isAccessibilityAvailable
            switch resolved {
            case let .click(point, _, _), let .scroll(_, _, point?):
                let target = action.target?.element(in: snapshot)
                self.target = target
                elements = SafetyPolicy.touched(at: point, target: target, snapshot: snapshot)
                needsApp = true
                needsTitle = target == nil
            case .type, .key:
                target = nil
                elements = snapshot.focused.map { [$0] } ?? []
                needsApp = true
                needsTitle = true
            case .scroll(_, _, nil), .openApp, .quitApp, .wait:
                target = nil
                elements = []
                needsApp = false
                needsTitle = false
            }
        }

        func matches(_ now: Scene) -> Bool {
            guard app == now.app, !needsApp || app != nil else { return false }
            guard isAccessibilityAvailable == now.isAccessibilityAvailable else { return false }
            guard !needsTitle || windowTitle == now.windowTitle else { return false }
            return elements.count == now.elements.count && zip(elements, now.elements).allSatisfy { Self.isSame($0, $1) }
        }

        /// The same element, whatever its number. The text inside a text box may have changed.
        static func isSame(_ a: UIElement, _ b: UIElement) -> Bool {
            let isNear = abs(a.frame.x - b.frame.x) <= 2 && abs(a.frame.y - b.frame.y) <= 2
                && abs(a.frame.width - b.frame.width) <= 2 && abs(a.frame.height - b.frame.height) <= 2
            return isNear && a.role == b.role && a.label == b.label && a.isEnabled == b.isEnabled && a.isSecure == b.isSecure
                && (Roles.textEntry.contains(a.role) || a.value == b.value)
        }
    }
}
