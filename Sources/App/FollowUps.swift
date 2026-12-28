/// The user's last few requests, so that "now close it" can be understood. Only the user's own words, held in memory
/// for a few minutes, never written down or logged.
struct RecentRequests {
    static let maxAge = Duration.seconds(180)
    static let maxCount = 3
    /// Longest request kept, in characters.
    static let maxLength = 200

    private var entries: [(words: String, at: ContinuousClock.Instant)] = []

    mutating func prune(at now: ContinuousClock.Instant) {
        entries.removeAll { $0.at.duration(to: now) > Self.maxAge }
    }

    mutating func add(_ words: String, at now: ContinuousClock.Instant) {
        prune(at: now)
        entries.append((String(words.prefix(Self.maxLength)), now))
        if entries.count > Self.maxCount { entries.removeFirst(entries.count - Self.maxCount) }
    }

    /// Oldest first.
    mutating func words(at now: ContinuousClock.Instant) -> [String] {
        prune(at: now)
        return entries.map(\.words)
    }
}

/// Whether words said over a task change it, rather than ask for something else.
enum Correction {
    private static let openings: Set<String> = ["no", "actually", "instead", "also"]

    static func isOne(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.filter { $0 != "please" }
        return words.first.map { openings.contains(String($0)) } ?? false
    }
}
