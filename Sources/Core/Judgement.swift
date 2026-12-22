import SwoopShared

/// One reason not to simply run an action.
struct Concern: Equatable, Sendable {
    let rule: SafetyRule
    let reason: String
}

/// Everything the safety checks found about one action. Judgements are only ever combined with `or`, which keeps every
/// concern, so no check can loosen another or hide what it found.
struct Judgement: Equatable, Sendable {
    /// Why the action must never run, if it must not.
    private(set) var blocked: Concern?
    private var found: [Concern] = []

    static let allow = Judgement()

    static func ask(rule: SafetyRule, reason: String) -> Judgement {
        Judgement(blocked: nil, found: [Concern(rule: rule, reason: reason)])
    }

    static func block(rule: SafetyRule, reason: String) -> Judgement {
        Judgement(blocked: Concern(rule: rule, reason: reason), found: [])
    }

    static func risky(_ kind: RiskKind) -> Judgement {
        switch kind {
        case .send: return .ask(rule: .sending, reason: "This may send or share something.")
        case .delete: return .ask(rule: .deleting, reason: "This may delete or discard something.")
        case .pay: return .ask(rule: .paying, reason: "This may spend or move money.")
        case .submit: return .ask(rule: .submitting, reason: "This may submit, change or agree to something.")
        case .quit: return .ask(rule: .quitting, reason: "This may quit an app or end something that is running.")
        }
    }

    static func risky(_ kinds: [RiskKind]) -> Judgement {
        kinds.reduce(.allow) { $0.or(.risky($1)) }
    }

    /// What to ask the user about, clearly named risks first.
    var questions: [Concern] {
        let named: Set<SafetyRule> = [.paying, .deleting, .sending, .quitting]
        return found.filter { named.contains($0.rule) } + found.filter { !named.contains($0.rule) }
    }

    var verdict: SafetyVerdict {
        if let blocked { return .block(rule: blocked.rule, reason: blocked.reason) }
        guard let first = questions.first else { return .allow }
        return .ask(rule: first.rule, reason: questions.map { $0.reason }.joined(separator: " "))
    }

    func or(_ other: Judgement) -> Judgement {
        Judgement(blocked: blocked ?? other.blocked, found: found + other.found.filter { !found.contains($0) })
    }
}

extension SafetyVerdict {
    /// The rule that fired, or nil when the action is allowed.
    public var rule: SafetyRule? {
        switch self {
        case .allow: return nil
        case let .ask(rule, _), let .block(rule, _): return rule
        }
    }
}
