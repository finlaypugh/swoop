import Foundation
import SwoopShared

/// One "open ..." at the start of what the user is saying.
public struct SpokenOpen: Equatable, Sendable {
    /// The name as it was said.
    public let name: String
    /// Opens an app or one of the fixed websites, never anything else.
    public let action: Action
    /// More words follow, so the name is all there.
    public let isComplete: Bool

    /// How long an incomplete name must stay the same before it is taken as complete.
    public var pause: Duration {
        // "Google" is often the start of a longer name, such as "Google Chrome".
        action == .openSite(.google) ? .milliseconds(1500) : .milliseconds(800)
    }

    /// The same thing to open, also when the recognizer has since changed the capitals or spacing, or added to or
    /// shortened an app's name: "Chrome" and "Google Chrome".
    public func isSame(as other: SpokenOpen) -> Bool {
        func words(_ text: String) -> Set<String> { Set(text.lowercased().split(separator: " ").map(String.init)) }
        if name.lowercased().filter({ !$0.isWhitespace }) == other.name.lowercased().filter({ !$0.isWhitespace }) {
            return true
        }
        guard case .openApp = action, case .openApp = other.action else { return false }
        let (mine, theirs) = (words(name), words(other.name))
        return mine.isSubset(of: theirs) || theirs.isSubset(of: mine)
    }
}

/// The chain of "open ..." commands that some words start with, and what comes after it.
public struct SpokenOpens: Equatable, Sendable {
    public let opens: [SpokenOpen]
    /// Everything after the chain, as it was said.
    public let tail: String

    private static let verbs: Set<String> = ["open", "launch"]
    private static let connectors: Set<String> = ["and", "then", "please"]
    private static let punctuation = CharacterSet(charactersIn: ".,!?")

    /// Reads the user's own words, never text from the screen.
    public static func read(_ text: String) -> SpokenOpens {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let words = tokens.map { $0.trimmingCharacters(in: punctuation).lowercased() }
        var opens: [SpokenOpen] = []
        var index = 0
        while index < words.count, words[index] == "please" { index += 1 }
        while index < words.count, verbs.contains(words[index]) {
            var end = index + 1
            var name: [String] = []
            var isComplete = false
            while end < words.count {
                if connectors.contains(words[end]) || verbs.contains(words[end]) {
                    isComplete = true
                    break
                }
                name.append(tokens[end].trimmingCharacters(in: punctuation))
                let isClosed = tokens[end].last.map { ".,!?".contains($0) } ?? false
                end += 1
                if isClosed {
                    isComplete = true
                    break
                }
            }
            let spoken = name.joined(separator: " ")
            guard !spoken.isEmpty, let action = InstantCommands.action(for: "open " + spoken) else { break }
            switch action {
            case .openApp, .openSite: break
            default: return SpokenOpens(opens: opens, tail: String(text[tokens[index].startIndex...]))
            }
            opens.append(SpokenOpen(name: spoken, action: action, isComplete: isComplete))
            index = end
            while index < words.count, connectors.contains(words[index]) { index += 1 }
        }
        let tail = index < tokens.count ? String(text[tokens[index].startIndex...]) : ""
        return SpokenOpens(opens: opens, tail: tail)
    }

    /// The request that is left when `done` has been opened. Empty when nothing is left, and nil when none of `done`
    /// is in these words, so that they stand as they are.
    public func rest(without done: [SpokenOpen]) -> String? {
        let left = opens.filter { open in !done.contains { $0.isSame(as: open) } }
        guard left.count < opens.count else { return nil }
        return (left.map { "open " + $0.name } + (tail.isEmpty ? [] : [tail])).joined(separator: " and ")
    }
}
