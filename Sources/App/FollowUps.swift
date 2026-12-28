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
        var words = text.lowercased().filter { $0 != "'" && $0 != "\u{2019}" }
            .split { !$0.isLetter }.map { String($0) }.filter { $0 != "please" }
        guard let first = words.first, openings.contains(first) else { return false }
        while let next = words.first, openings.contains(next) { words.removeFirst() }
        // Calling something off is not a change to carry on with.
        if let next = words.first, ["stop", "cancel", "nevermind", "dont"].contains(next) { return false }
        return !words.starts(with: ["never", "mind"])
    }
}
