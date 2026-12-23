import Foundation
import SwoopShared

/// Counts the steps of one task. There is no way to refill it; start a new gate for a new task.
public struct TaskBudget: Equatable, Sendable {
    /// Actions checked so far.
    public private(set) var used = 0
    /// Commands that only talk or look, counted on their own. They share the same limit, so a task cannot go on for ever.
    public private(set) var repliesUsed = 0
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

    mutating func takeReply() -> Bool {
        guard repliesUsed < limit else { return false }
        repliesUsed += 1
        return true
    }
}

/// Where to show the marker, and what to write next to it. Nothing that could be performed.
public struct StepMarker: Equatable, Sendable {
    public let point: ScreenPoint
    public let label: String
}

/// What the task loop must do next.
public enum StepDecision: Equatable, Sendable {
    /// Perform exactly this action now.
    case run(ResolvedAction)
    /// Show the question, and the marker if there is one. Perform nothing until `StepGate.confirm` returns `run`.
    case needsConfirmation(ConfirmationRequest, StepMarker?)
    /// Do not perform it. The reason can be shown to the user and told to the model.
    case refused(reason: String)
    /// The task has used all its steps. Stop the task.
    case budgetExhausted
    /// The command does nothing to the screen: look, say, done or escalate.
    case notAnAction(ModelCommand)
}

/// The one door every action goes through, whether it came from the model or from an instant command.
///
/// Make one gate per task, and perform only what `run` holds. Every action checked uses one step, including refused
/// ones. It is a class so that a copy cannot double the steps or the open question; only the task loop should hold it.
///
/// Two snapshots matter. `seen` is the one sent to the model for this reply (with `image`): element numbers and pixels
/// only mean something there. `now` is taken right before the call: safety is judged on it. A click, or a scroll at a
/// place, runs only if the same thing is still in the same place. Typing and keys go wherever the focus is now, but
/// only in the app the model saw, or in the one this reply itself opened.
///
/// Call `beginReply` when a new reply from the model starts.
public final class StepGate {
    public private(set) var budget: TaskBudget
    /// The rules behind the last refusal or question, for logs, most important first. Empty when no rule was involved.
    public private(set) var lastRules: [SafetyRule] = []
    public var lastRule: SafetyRule? { lastRules.first }

    private let clock: () -> ContinuousClock.Instant
    private let asksLess: Bool
    private var pending: Pending?
    /// The screen the current reply was based on, and the app that reply opened last, if any.
    private var replySeen: ScreenSnapshot?
    private var opened: String?

    /// How long a question can be answered.
    static let answerTime = Duration.seconds(180)
    /// The same when neither the elements nor the window title can show that the screen has changed.
    static let blindAnswerTime = Duration.seconds(10)
    private static let changed = "The screen has changed, so nothing was done."

    /// With `asksLess` there is no question when nothing risky was found and Swoop is merely not sure. `clock` is only
    /// there for tests.
    public init(
        budget: TaskBudget = TaskBudget(), asksLess: Bool = false,
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.budget = budget
        self.asksLess = asksLess
        self.clock = clock
    }

    private func judge(
        _ action: Action, _ resolved: ResolvedAction, _ snapshot: ScreenSnapshot, _ riskHint: RiskKind?
    ) -> Judgement {
        let found = SafetyPolicy.judge(action, resolved: resolved, snapshot: snapshot, riskHint: riskHint)
        return asksLess ? found.withoutDoubts : found
    }

    /// Call when a new reply from the model starts, before checking its commands. What an earlier reply opened no longer
    /// counts, and its open question is closed.
    public func beginReply() {
        replySeen = nil
        opened = nil
        pending = nil
    }

    /// Checks a command from the model.
    public func check(
        _ command: ModelCommand, seen: ScreenSnapshot, image: ScreenImage?, now: ScreenSnapshot
    ) -> StepDecision {
        if seen != replySeen {
            replySeen = seen
            opened = nil
        }
        guard case let .action(action, hint) = command else {
            pending = nil
            lastRules = []
            switch command {
            case .done:
                replySeen = nil
                return .notAnAction(command)
            case .look, .escalate:
                replySeen = nil
            case .say, .action:
                break
            }
            guard budget.takeReply() else {
                lastRules = [.stepLimit]
                return .budgetExhausted
            }
            return .notAnAction(command)
        }
        return check(action, riskHint: hint, seen: seen, image: image, now: now)
    }

    /// Checks an instant command, which never names a place on the screen.
    public func check(instant action: Action, now: ScreenSnapshot) -> StepDecision {
        check(action, riskHint: nil, seen: nil, image: nil, now: now)
    }

    private func check(
        _ given: Action, riskHint: RiskKind?, seen: ScreenSnapshot?, image: ScreenImage?, now: ScreenSnapshot
    ) -> StepDecision {
        pending = nil
        lastRules = []
        guard budget.take() else {
            lastRules = [.stepLimit]
            return .budgetExhausted
        }
        guard var action = ActionLimits.checked(given), action.target == nil || seen != nil else {
            return refuse([.brokenReply], "That command is not valid.")
        }
        var resolved: ResolvedAction
        switch ActionResolver.resolve(action, snapshot: seen ?? now, image: image) {
        case let .failure(failure): return refuse([], failure.reason)
        case let .success(value): resolved = value
        }
        if let seen, now.knownApp != nil {
            if action.target != nil {
                let scene = Scene(action, resolved, seen)
                guard let current = Self.refind(action, resolved, from: scene, in: now, afterQuestion: false) else {
                    return refuse([], Self.changed)
                }
                (action, resolved) = current
            } else if Self.usesKeyboard(action), !isExpected(now, after: seen) {
                return refuse([], "The app in front is not the one this was meant for, so nothing was typed.")
            }
        }
        let judgement = judge(action, resolved, now, riskHint)
        if let blocked = judgement.blocked { return refuse([blocked.rule], blocked.reason) }
        let questions = judgement.questions
        let scene = Scene(action, resolved, now)
        if scene.needsApp, now.knownApp == nil {
            return refuse(questions.map { $0.rule }, "Swoop cannot tell which app is in front.")
        }
        guard let first = questions.first else { return run(action, resolved, isFromModel: seen != nil) }

        lastRules = Self.unique(questions.map { $0.rule })
        let point = Self.point(of: resolved)
        let title = ActionDescriber.describe(action, snapshot: now, point: point)
        let request = ConfirmationRequest(
            title: title + "?", detail: detail(questions, action), confirmLabel: Self.confirmLabel(first.rule)
        )
        let isBlind = scene.needsApp && !now.isAccessibilityAvailable && ScreenText.clean(now.windowTitle ?? "").isEmpty
        pending = Pending(
            id: request.id, action: action, resolved: resolved, riskHint: riskHint, questions: questions, scene: scene,
            isFromModel: seen != nil, expires: clock().advanced(by: isBlind ? Self.blindAnswerTime : Self.answerTime)
        )
        return .needsConfirmation(request, point.map { StepMarker(point: $0, label: title) })
    }

    /// Call with the user's answer and a fresh snapshot. Runs the action only if the answer is yes, the question is the
    /// latest one and at most three minutes old (ten seconds when Swoop is blind to changes), nothing new is worrying about it, and the front app, the window and the
    /// target are still what they were when it was asked. Each question works once.
    public func confirm(_ id: UUID, approved: Bool, now: ScreenSnapshot) -> StepDecision {
        guard let asked = pending, asked.id == id else { return .refused(reason: "That question is no longer open.") }
        pending = nil
        lastRules = []
        guard approved else { return .refused(reason: "You said no.") }
        guard clock() <= asked.expires else { return .refused(reason: "The question was open for too long, so nothing was done.") }
        guard let (action, resolved) = Self.refind(asked.action, asked.resolved, from: asked.scene, in: now, afterQuestion: true)
        else { return refuse([], Self.changed) }
        // What is written, chosen and charged is what the user agreed to, so it must be what they saw.
        let sends: Set<SafetyRule> = [.sending, .paying, .submitting]
        let rules = Set(asked.questions.map { $0.rule })
        if asked.scene.needsApp, !rules.isDisjoint(with: sends) {
            let current = Scene(action, resolved, now)
            if asked.scene.written != current.written || (rules.contains(.paying) && asked.scene.numbers != current.numbers) {
                return refuse([], "The text on the screen has changed since the question, so nothing was done.")
            }
        }
        let judgement = judge(action, resolved, now, asked.riskHint)
        if let blocked = judgement.blocked { return refuse([blocked.rule], blocked.reason) }
        // The user agreed to what was asked, not to anything new.
        let new = judgement.questions.filter { !asked.questions.contains($0) }
        guard new.isEmpty else { return refuse(new.map { $0.rule }, Self.changed) }
        return run(action, resolved, isFromModel: asked.isFromModel)
    }

    private func run(_ action: Action, _ resolved: ResolvedAction, isFromModel: Bool) -> StepDecision {
        if isFromModel, case let .openApp(name) = action { opened = name }
        return .run(resolved)
    }

    /// True when the front app is the one this reply opened or, if it opened none, the one the model saw. After anything
    /// else that brings another app forward, the model has to look again.
    private func isExpected(_ now: ScreenSnapshot, after seen: ScreenSnapshot) -> Bool {
        guard let opened else { return now.app == seen.app }
        guard let app = now.app else { return false }
        if app.bundleID.lowercased() == opened.lowercased() { return true }
        let name = opened.lowercased().hasSuffix(".app") ? String(opened.dropLast(4)) : opened
        func bare(_ text: String) -> String { ScreenText.clean(text).lowercased().filter { !$0.isWhitespace } }
        // "Chrome" opens "Google Chrome".
        let words = Set(ScreenText.clean(app.name).lowercased().split(separator: " "))
        let wanted = Set(ScreenText.clean(name).lowercased().split(separator: " "))
        return !wanted.isEmpty && (bare(app.name) == bare(name) || wanted.isSubset(of: words))
    }

    private func refuse(_ rules: [SafetyRule], _ reason: String) -> StepDecision {
        lastRules = Self.unique(rules)
        return .refused(reason: reason)
    }

    /// The same action on the screen as it is now, or nil when the front app or the target is no longer the same.
    private static func refind(
        _ action: Action, _ resolved: ResolvedAction, from scene: Scene, in now: ScreenSnapshot, afterQuestion: Bool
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
        return scene.matches(Scene(action, resolved, now), sameTitle: afterQuestion) ? (action, resolved) : nil
    }

    private static func usesKeyboard(_ action: Action) -> Bool {
        switch action {
        case .type, .key: return true
        case .click, .scroll, .openApp, .quitApp, .openSite, .wait: return false
        }
    }

    private static func point(of resolved: ResolvedAction) -> ScreenPoint? {
        switch resolved {
        case let .click(point, _, _): return point
        case let .scroll(_, _, point): return point
        case .type, .key, .openApp, .quitApp, .openSite, .wait: return nil
        }
    }

    private static func unique(_ rules: [SafetyRule]) -> [SafetyRule] {
        rules.reduce(into: []) { result, rule in
            if !result.contains(rule) { result.append(rule) }
        }
    }

    /// Every concern and, for typing, the whole text, so that the user sees all of what they agree to.
    private func detail(_ questions: [Concern], _ action: Action) -> String {
        var notes = questions.map { $0.reason }
        guard case let .type(text) = action else { return notes.joined(separator: " ") }
        switch TypedEnd(text) {
        case .lineBreak: notes.append("The text ends with a line break, which presses return.")
        case .tab: notes.append("The text ends with a tab, which moves to another box.")
        case .plain, .goesOn: break
        }
        // Other unseen characters are refused; these are allowed but show nothing.
        if text.unicodeScalars.contains(where: { $0 == "\u{200C}" || $0 == "\u{2800}" }) {
            notes.append("The text has characters in it that cannot be seen.")
        }
        return notes.joined(separator: " ") + "\n\nText: " + text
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

    private struct Pending {
        let id: UUID
        let action: Action
        let resolved: ResolvedAction
        let riskHint: RiskKind?
        let questions: [Concern]
        let scene: Scene
        let isFromModel: Bool
        let expires: ContinuousClock.Instant
    }

    /// What a decision was based on.
    private struct Scene {
        let app: AppInfo?
        let windowTitle: String?
        let isAccessibilityAvailable: Bool
        let target: UIElement?
        /// What a click would press, or what has the keyboard focus.
        let elements: [UIElement]
        /// What is written in the text boxes and headings, how each option is set, and every price.
        let written: [String]
        /// Every other text with a number in it, such as an amount without a currency sign. Clock times are left out.
        let numbers: [String]
        /// False for actions that do not depend on what is in front, such as quitting an app by name.
        let needsApp: Bool

        init(_ action: Action, _ resolved: ResolvedAction, _ snapshot: ScreenSnapshot) {
            app = snapshot.app
            windowTitle = snapshot.windowTitle
            isAccessibilityAvailable = snapshot.isAccessibilityAvailable
            var written: [String] = []
            var numbers: [String] = []
            for element in snapshot.elements + (snapshot.focused.map { [$0] } ?? []) {
                let text = element.label + "\n" + (element.value ?? "")
                if Roles.textEntry.contains(element.role) {
                    written.append(element.value ?? "")
                } else if Roles.choice.contains(element.role) || element.role == "AXHeading"
                    || text.unicodeScalars.contains(where: { $0.properties.generalCategory == .currencySymbol }) {
                    written.append(text)
                } else if !text.contains(":"), text.contains(where: { $0.isNumber }) {
                    numbers.append(text)
                }
            }
            self.written = written
            self.numbers = numbers
            switch resolved {
            case let .click(point, _, _), let .scroll(_, _, point?):
                let target = action.target?.element(in: snapshot)
                self.target = target
                elements = SafetyPolicy.touched(at: point, target: target, snapshot: snapshot)
                needsApp = true
            case .type, .key:
                target = nil
                // Space presses the control that has the focus, and whatever is on it.
                elements = snapshot.focused.map { focused -> [UIElement] in
                    guard case .key = resolved, Roles.pressable.contains(focused.role) else { return [focused] }
                    return SafetyPolicy.touched(at: focused.frame.center, target: focused, snapshot: snapshot)
                } ?? []
                needsApp = true
            case .scroll(_, _, nil), .openApp, .quitApp, .openSite, .wait:
                target = nil
                elements = []
                needsApp = false
            }
        }

        /// The window title must also match after a question, and for spots that no element identifies.
        func matches(_ now: Scene, sameTitle: Bool) -> Bool {
            guard needsApp else { return true }
            guard app == now.app, isAccessibilityAvailable == now.isAccessibilityAvailable else { return false }
            guard windowTitle == now.windowTitle || !(sameTitle || target == nil) else { return false }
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
