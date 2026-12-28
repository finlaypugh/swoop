import Foundation
import SwoopShared

/// Shows that the user agreed to use Fable. Only `ModelRouter` can make one, and only while its question is open.
public struct FableApproval: Equatable, Sendable {
    fileprivate init() {}
}

/// What to do about the model for the next request.
public enum RouteDecision: Equatable, Sendable {
    /// Send with this tier.
    case use(ModelTier)
    /// Ask the user first: Fable may bill extra. Then call `answerFable(approved:)`.
    case confirmFable
    /// The user only changed the model, so there is nothing to send. After "use opus for this" it holds for the next task
    /// only, and `ModelRouter.choice` stays as it was.
    case choiceChanged(ModelChoice)
    /// No model works on the account.
    case noneAvailable
}

/// The outcome of routing a new task.
public struct TaskRoute: Equatable, Sendable {
    public var decision: RouteDecision
    /// The request without any "use opus" words. Empty when the user only changed the model.
    public var text: String
}

/// Picks the model tier. Pure: the caller reports what happened and gets a decision back.
public struct ModelRouter: Sendable {
    /// Failed attempts on one tier before moving up.
    static let failuresBeforeMovingUp = 2

    /// The user's standing choice, from the interface or from saying "use opus" on its own.
    public private(set) var choice: ModelChoice
    /// The tier in use for the current task. Nil before the first decision, while a Fable question is open, and when no
    /// model works.
    public private(set) var currentTier: ModelTier?
    /// The tier the user asked for, when it does not work and `currentTier` stands in for it. Show this to the user.
    public private(set) var replacedTier: ModelTier?
    /// The user's approval of Fable, to pass to `ClaudeClient.send(_:fableApproval:)`. Nil until they agree.
    public private(set) var fableApproval: FableApproval?

    private var taskChoice: ModelChoice?
    /// A model named for the next task alone.
    private var nextTaskChoice: ModelChoice?
    private var autoTier: ModelTier = .haiku
    private var failures = 0
    private var failingTier: ModelTier?
    private var isAskingAboutFable = false
    private var unavailable: Set<ModelTier> = []

    public init(choice: ModelChoice = .auto) {
        self.choice = choice
    }

    /// Sets the standing choice. Applies from the next decision. Picking a tier that failed before tries it again.
    public mutating func setChoice(_ choice: ModelChoice) {
        self.choice = choice
        taskChoice = nil
        nextTaskChoice = nil
        isAskingAboutFable = false
        if case .fixed(let tier) = choice { unavailable.remove(tier) }
    }

    /// Starts a task. A model named along with a request applies to that task; named alone, it becomes the standing choice.
    public mutating func startTask(_ text: String) -> TaskRoute {
        taskChoice = nil
        failures = 0
        isAskingAboutFable = false
        var request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let spoken = ModelPhrase.parse(text) {
            request = spoken.remaining
            if request.isEmpty {
                if ModelPhrase.isForOneTask(text) {
                    nextTaskChoice = spoken.choice
                } else {
                    setChoice(spoken.choice)
                }
                return TaskRoute(decision: .choiceChanged(spoken.choice), text: "")
            }
            taskChoice = spoken.choice
        }
        taskChoice = taskChoice ?? nextTaskChoice
        nextTaskChoice = nil
        autoTier = Self.startingTier(for: request)
        return TaskRoute(decision: decide(), text: request)
    }

    /// Carries the current task on with changed words. The choice and the tier stay, unless the words name a model,
    /// which then holds for this task.
    public mutating func amendTask(_ text: String) -> TaskRoute {
        var request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let spoken = ModelPhrase.parse(text) {
            taskChoice = spoken.choice
            if !spoken.remaining.isEmpty { request = spoken.remaining }
        }
        return TaskRoute(decision: decide(), text: request)
    }

    /// The decision for the next request of the current task.
    public mutating func decide() -> RouteDecision {
        let wanted: ModelTier
        switch taskChoice ?? choice {
        case .auto: wanted = autoTier
        case .fixed(let tier): wanted = tier
        }
        currentTier = nil
        replacedTier = nil
        guard let tier = usable(wanted) else { return .noneAvailable }
        if tier == .fable && fableApproval == nil {
            isAskingAboutFable = true
            return .confirmFable
        }
        if tier != wanted && isPinned { replacedTier = wanted }
        currentTier = tier
        return .use(tier)
    }

    /// Records the user's answer about Fable. A yes counts only while the question is open. After a no, Fable is
    /// dropped as the choice, and whatever choice is left applies.
    public mutating func answerFable(approved: Bool) -> RouteDecision {
        if !approved {
            withdrawFable()
        } else if isAskingAboutFable {
            fableApproval = FableApproval()
        }
        isAskingAboutFable = false
        return decide()
    }

    /// Takes back the approval of Fable, and stops choosing it.
    public mutating func withdrawFable() {
        fableApproval = nil
        if taskChoice == .fixed(.fable) { taskChoice = nil }
        if choice == .fixed(.fable) { choice = .auto }
    }

    /// Records a failed attempt. After two in a row on one tier, Auto moves up. A pinned tier stays.
    public mutating func recordFailure() -> RouteDecision {
        if failingTier != currentTier { failures = 0 }
        failingTier = currentTier
        failures += 1
        if failures >= Self.failuresBeforeMovingUp { moveUp() }
        return decide()
    }

    /// Records an attempt that worked, so earlier failures no longer count.
    public mutating func recordSuccess() {
        failures = 0
    }

    /// The model asked for a stronger one. Auto moves up; a pinned tier stays.
    public mutating func escalate() -> RouteDecision {
        moveUp()
        return decide()
    }

    /// Records that a tier does not work on the account, and falls back.
    public mutating func markUnavailable(_ tier: ModelTier) -> RouteDecision {
        unavailable.insert(tier)
        return decide()
    }

    private var isPinned: Bool { (taskChoice ?? choice) != .auto }

    private mutating func moveUp() {
        failures = 0
        // A pinned tier stays, and what Auto would use is left alone. From Opus there is nowhere to go.
        guard !isPinned, autoTier != .opus else { return }
        // Start from the tier really in use, which may differ after a fallback. Never reaches Fable.
        var next = (currentTier ?? autoTier).nextAutomaticTier
        if let tier = next, unavailable.contains(tier) { next = tier.nextAutomaticTier }
        autoTier = next ?? .opus
    }

    /// The tier itself if it works, or the nearest one that does. Fable is never a fallback.
    private func usable(_ tier: ModelTier) -> ModelTier? {
        let order: [ModelTier]
        switch tier {
        case .haiku: order = [.haiku, .sonnet, .opus]
        case .sonnet: order = [.sonnet, .opus, .haiku]
        case .opus: order = [.opus, .sonnet, .haiku]
        case .fable: order = [.fable, .opus, .sonnet, .haiku]
        }
        return order.first { !unavailable.contains($0) }
    }

    /// Where Auto starts: Haiku, unless the request looks multi-step (Sonnet) or hard (Opus).
    static func startingTier(for request: String) -> ModelTier {
        func count(_ pattern: String) -> Int {
            let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            return regex?.numberOfMatches(in: request, range: NSRange(request.startIndex..., in: request)) ?? 0
        }
        // Only as the verb of a request: "research this", not "open the research folder".
        let hard = "(?:^\\s*|[,.;:!?]\\s*|\\b(?:and|then|please|to|you|me|help)\\s+)"
            + "(?:figure\\s+out|work\\s+out|debug|troubleshoot|investigate|analy[sz]e|compare|research"
            + "|plan\\s+(?:a|an|my|the|out)|reorgani[sz]e|think\\s+hard)\\b"
        if count(hard) > 0 { return .opus }
        let sequence = count("\\b(?:then|after\\s+that|afterwards|finally|also|step\\s+by\\s+step)\\b|;|\\n")
        if sequence > 0 || count("\\band\\b") >= 2 || count("\\S+") > 30 { return .sonnet }
        return .haiku
    }
}
