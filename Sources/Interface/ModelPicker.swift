import SwoopShared

/// One row in the model picker.
public struct ModelOption: Equatable, Identifiable, Sendable {
    public let choice: ModelChoice
    public let title: String
    public var id: String { title }
}

/// What the model picker and badge show.
enum ModelPicker {
    static let extraCost = "may cost extra"

    static func title(for tier: ModelTier) -> String {
        tier == .fable ? "\(tier.displayName) (\(extraCost))" : tier.displayName
    }

    /// Auto first, then the available tiers from cheapest to strongest.
    static func options(available: [ModelTier]) -> [ModelOption] {
        let tiers = ModelTier.allCases.filter { available.contains($0) }
        return [ModelOption(choice: .auto, title: "Auto")]
            + tiers.map { ModelOption(choice: .fixed($0), title: title(for: $0)) }
    }

    /// The badge's name and detail. `inUse` is the tier the App last reported.
    static func badge(choice: ModelChoice, inUse: ModelTier?) -> (name: String, detail: String?) {
        let pinned: ModelTier?
        if case .fixed(let tier) = choice { pinned = tier } else { pinned = nil }
        guard let tier = inUse ?? pinned else { return ("Auto", nil) }
        if tier == .fable { return (tier.displayName, extraCost) }
        return (tier.displayName, pinned == nil ? "Auto" : "Pinned")
    }
}
