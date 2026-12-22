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
/// Make one gate per task. Take a fresh snapshot right before each call and perform only what `run` holds.
/// Every action checked uses one step, including refused ones, so a task cannot go round in circles.
public struct StepGate: Sendable {
    public private(set) var budget: TaskBudget
    /// The rule behind the last refusal or question, for logs.
    public private(set) var lastRule: SafetyRule?
    private var pending: Pending?

    public init(budget: TaskBudget = TaskBudget()) {
        self.budget = budget
    }

    /// Checks a command from the model.
    public mutating func check(_ command: ModelCommand, snapshot: ScreenSnapshot, image: ScreenImage?) -> StepDecision {
        guard case let .action(action, hint) = command else {
            pending = nil
            lastRule = nil
            return .notAnAction(command)
        }
        return check(action, riskHint: hint, snapshot: snapshot, image: image)
    }

    /// Checks an action, such as an instant command.
    public mutating func check(
        _ action: Action, riskHint: RiskKind? = nil, snapshot: ScreenSnapshot, image: ScreenImage?
    ) -> StepDecision {
        pending = nil
        lastRule = nil
        guard budget.take() else {
            lastRule = .stepLimit
            return .budgetExhausted
        }
        guard let action = ActionLimits.checked(action) else {
            return refuse(.brokenReply, "That command is not valid.")
        }
        let resolved: ResolvedAction
        switch ActionResolver.resolve(action, snapshot: snapshot, image: image) {
        case let .failure(failure): return refuse(.brokenReply, failure.reason)
        case let .success(value): resolved = value
        }
        let assessment = SafetyPolicy.assess(action, resolved: resolved, snapshot: snapshot, riskHint: riskHint)
        switch assessment.verdict {
        case .allow:
            return .run(resolved)
        case let .block(reason):
            return refuse(assessment.rule, reason)
        case let .ask(reason):
            lastRule = assessment.rule
            let request = ConfirmationRequest(
                title: ActionDescriber.describe(action, snapshot: snapshot) + "?",
                detail: detail(reason, action),
                confirmLabel: Self.confirmLabel(assessment.rule)
            )
            pending = Pending(
                id: request.id, action: action, resolved: resolved, riskHint: riskHint, rule: assessment.rule,
                scene: Scene(action, resolved, snapshot)
            )
            return .needsConfirmation(request, resolved)
        }
    }

    /// Call with the user's answer and a fresh snapshot. Runs the action only if the answer is yes, the question is the
    /// latest one, and the front app and the target are still what they were when it was asked. Each question works once.
    public mutating func confirm(_ id: UUID, approved: Bool, snapshot: ScreenSnapshot) -> StepDecision {
        guard let asked = pending, asked.id == id else { return .refused(reason: "That question is no longer open.") }
        pending = nil
        lastRule = asked.rule
        guard approved else { return .refused(reason: "You said no.") }

        let changed = "The screen changed since the question was asked, so nothing was done."
        var action = asked.action
        var resolved = asked.resolved
        if case let .click(.element, button, count) = asked.action {
            // Numbers may differ in the new snapshot, so find the element by what it is and where it is.
            guard let old = asked.scene.target,
                  let same = snapshot.elements.first(where: { Scene.isSame($0, old) }) else { return .refused(reason: changed) }
            action = .click(target: .element(id: same.id), button: button, count: count)
            guard case let .success(value) = ActionResolver.resolve(action, snapshot: snapshot, image: nil) else {
                return .refused(reason: changed)
            }
            resolved = value
        }
        guard asked.scene.matches(Scene(action, resolved, snapshot)) else { return .refused(reason: changed) }

        let assessment = SafetyPolicy.assess(action, resolved: resolved, snapshot: snapshot, riskHint: asked.riskHint)
        switch assessment.verdict {
        case .allow:
            return .run(resolved)
        case .ask:
            // The user agreed to one kind of risk, not to a new one.
            return assessment.rule == asked.rule ? .run(resolved) : .refused(reason: changed)
        case let .block(reason):
            return refuse(assessment.rule, reason)
        }
    }

    private mutating func refuse(_ rule: SafetyRule?, _ reason: String) -> StepDecision {
        lastRule = rule
        return .refused(reason: reason)
    }

    private func detail(_ reason: String, _ action: Action) -> String {
        guard case let .type(text) = action, text.unicodeScalars.contains(where: { Scalars.isLineBreak($0) }) else {
            return reason
        }
        return reason + " The text has line breaks, which count as pressing return."
    }

    private static func confirmLabel(_ rule: SafetyRule?) -> String {
        switch rule {
        case .sending?: return "Send"
        case .deleting?: return "Delete"
        case .paying?: return "Pay"
        case .quitting?: return "Quit"
        default: return "Continue"
        }
    }

    private struct Pending: Sendable {
        let id: UUID
        let action: Action
        let resolved: ResolvedAction
        let riskHint: RiskKind?
        let rule: SafetyRule?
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
            case let .click(point, _, _):
                var target: UIElement?
                if case let .click(.element(id), _, _) = action { target = snapshot.element(id: id) }
                self.target = target
                elements = SafetyPolicy.touched(at: point, target: target, snapshot: snapshot)
                needsApp = true
                needsTitle = target == nil
            case .type, .key:
                target = nil
                elements = snapshot.focused.map { [$0] } ?? []
                needsApp = true
                needsTitle = true
            case .scroll, .openApp, .quitApp, .wait:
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
