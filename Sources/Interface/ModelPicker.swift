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

    /// Auto first, then the available tiers from cheapest to strongest. The chosen tier is always listed, and
    /// marked if it is known to be unavailable. An empty list means that the tiers are not known yet.
    static func options(available: [ModelTier], choice: ModelChoice = .auto) -> [ModelOption] {
        let tiers = ModelTier.allCases.filter { available.contains($0) || choice == .fixed($0) }
        return [ModelOption(choice: .auto, title: "Auto")]
            + tiers.map { tier in
                let isMissing = !available.isEmpty && !available.contains(tier)
                let title = isMissing ? "\(tier.displayName) (not available)" : title(for: tier)
                return ModelOption(choice: .fixed(tier), title: title)
            }
    }

    /// The badge's name and detail. `inUse` is the tier the App last reported.
    static func badge(choice: ModelChoice, inUse: ModelTier?) -> (name: String, detail: String?) {
        let pinned: ModelTier?
        if case .fixed(let tier) = choice { pinned = tier } else { pinned = nil }
        guard let tier = inUse ?? pinned else { return ("Auto", nil) }
        if tier == .fable { return (tier.displayName, extraCost) }
        guard let pinned else { return (tier.displayName, "Auto") }
        return (tier.displayName, pinned == tier ? "Pinned" : nil)
    }
}
