import Foundation
import SwoopShared

/// Finds a request for a particular model in what the user said, such as "use opus to tidy this up".
public enum ModelPhrase {
    /// The model asked for, and the request without those words. Nil when no model was named.
    public static func parse(_ text: String) -> (choice: ModelChoice, remaining: String)? {
        let range = NSRange(text.startIndex..., in: text)
        if auto?.firstMatch(in: text, range: range) != nil { return (.auto, "") }
        for pattern in [prefix, suffix] {
            guard let match = pattern?.firstMatch(in: text, range: range),
                  let whole = Range(match.range, in: text) else { continue }
            for group in 1..<match.numberOfRanges {
                guard let named = Range(match.range(at: group), in: text),
                      let tier = ModelTier(rawValue: text[named].lowercased()) else { continue }
                var remaining = text
                remaining.removeSubrange(whole)
                return (.fixed(tier), remaining.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return nil
    }

    private static let names = "(haiku|sonnet|opus|fable)(?![\\w'\u{2019}-])"
    private static let opening = "^\\s*(?:(?:hey|ok|okay)\\s+swoop[,.!]?\\s+|please\\s+)*"

    private static let auto = regex(
        opening + "(?:use|switch\\s+to)\\s+auto(?:matic)?(?:\\s+(?:model|mode))?(?:\\s+please)?\\s*[.!]?\\s*$"
    )
    private static let prefix = regex(
        opening + "(?:use|using|with|switch\\s+to|ask)\\s+(?:the\\s+|claude\\s+)?" + names
            + "(?:\\s+model)?(?:\\s+please)?(?:\\s+for\\s+(?:this|that|now)(?:\\s+(?:one|task))?)?"
            + "\\s*[,:;.!]*\\s*(?:(?:to|and\\s+then|and|then)\\s+)?"
    )
    private static let suffix = regex(
        "(?:(?:[,.;]\\s*(?:and\\s+|please\\s+)?|\\s+and\\s+)use\\s+(?:the\\s+|claude\\s+)?" + names + "(?:\\s+model)?"
            + "|\\s+(?:using|with)\\s+(?:the\\s+|claude\\s+)?" + names + "\\s+model)"
            + "(?:\\s+please)?(?:\\s+for\\s+this)?\\s*[.!]?\\s*$"
    )

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

/// What to do about the model for the next request.
public enum RouteDecision: Equatable, Sendable {
    /// Send with this tier.
    case use(ModelTier)
    /// Ask the user first: Fable may bill extra. Then call `answerFable(approved:)`.
    case confirmFable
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
    /// The tier in use for the current task. Nil before the first task and while waiting for a Fable answer.
    public private(set) var currentTier: ModelTier?

    private var taskChoice: ModelChoice?
    private var autoTier: ModelTier = .haiku
    private var failures = 0
    private var isFableApproved = false
    private var unavailable: Set<ModelTier> = []

    public init(choice: ModelChoice = .auto) {
        self.choice = choice
    }

    /// Sets the standing choice. Applies from the next decision.
    public mutating func setChoice(_ choice: ModelChoice) {
        self.choice = choice
        taskChoice = nil
    }

    /// Starts a task. A model named along with a request applies to that task; named alone, it becomes the standing choice.
    public mutating func startTask(_ text: String) -> TaskRoute {
        taskChoice = nil
        failures = 0
        var request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let spoken = ModelPhrase.parse(text) {
            request = spoken.remaining
            if request.isEmpty {
                choice = spoken.choice
            } else {
                taskChoice = spoken.choice
            }
        }
        autoTier = Self.startingTier(for: request)
        return TaskRoute(decision: decide(), text: request)
    }

    /// The decision for the next request of the current task.
    public mutating func decide() -> RouteDecision {
        let wanted: ModelTier
        switch taskChoice ?? choice {
        case .auto: wanted = autoTier
        case .fixed(let tier): wanted = tier
        }
        guard let tier = usable(wanted) else {
            currentTier = nil
            return .noneAvailable
        }
        if tier == .fable && !isFableApproved {
            currentTier = nil
            return .confirmFable
        }
        currentTier = tier
        return .use(tier)
    }

    /// Records the user's answer about Fable. If they decline, Swoop goes back to Auto.
    public mutating func answerFable(approved: Bool) -> RouteDecision {
        if approved {
            isFableApproved = true
        } else {
            if taskChoice == .fixed(.fable) { taskChoice = nil }
            if choice == .fixed(.fable) { choice = .auto }
        }
        return decide()
    }

    /// Records a failed attempt. After two on one tier, Auto moves up. A pinned tier stays.
    public mutating func recordFailure() -> RouteDecision {
        failures += 1
        if failures >= Self.failuresBeforeMovingUp { moveUp() }
        return decide()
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

    private mutating func moveUp() {
        failures = 0
        // Start from the tier really in use, which may differ after a fallback. Never reaches Fable.
        switch currentTier ?? autoTier {
        case .haiku: autoTier = unavailable.contains(.sonnet) ? .opus : .sonnet
        case .sonnet, .opus, .fable: autoTier = .opus
        }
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
        let hard = "\\b(?:figure\\s+out|work\\s+out|debug|troubleshoot|investigate|analy[sz]e|compare|research"
            + "|plan\\s+(?:a|an|my|the|out)|reorgani[sz]e|step\\s+by\\s+step|think\\s+hard)\\b"
        if count(hard) > 0 { return .opus }
        let sequence = count("\\b(?:then|after\\s+that|afterwards|finally|also)\\b|;|\\n")
        if sequence > 0 || count("\\band\\b") >= 2 || count("\\S+") > 30 { return .sonnet }
        return .haiku
    }
}
