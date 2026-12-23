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

    fileprivate static let verbs: Set<String> = ["open", "launch"]
    fileprivate static let connectors: Set<String> = ["and", "then", "please"]
    fileprivate static let punctuation = CharacterSet(charactersIn: ".,!?")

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

/// A request that is nothing but two or more things to open, as "open Chrome and Spotify" is.
public enum OpenChain {
    /// Nil when anything else is in the request. A name after "and" may not be an app at all, so the caller must check
    /// that every app named here is installed, and give the whole request to the model if not. `text` must be the
    /// user's own words, never text from the screen.
    public static func read(_ text: String) -> [SpokenOpen]? {
        guard text.unicodeScalars.count <= 300,
              !text.unicodeScalars.contains(where: { Scalars.isControl($0) || Scalars.isLineBreak($0) }) else { return nil }
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let words = tokens.map { $0.trimmingCharacters(in: SpokenOpens.punctuation).lowercased() }
        var index = 0
        while index < words.count, words[index] == "please" { index += 1 }
        guard index < words.count, SpokenOpens.verbs.contains(words[index]) else { return nil }
        var opens: [SpokenOpen] = []
        // A name without "open" counts only after "and", "then" or a comma.
        var isJoined = false
        while index < words.count {
            if SpokenOpens.verbs.contains(words[index]) {
                index += 1
            } else if !isJoined {
                return nil
            }
            isJoined = false
            var name: [String] = []
            while index < words.count, !SpokenOpens.connectors.contains(words[index]),
                  !SpokenOpens.verbs.contains(words[index]) {
                name.append(tokens[index].trimmingCharacters(in: SpokenOpens.punctuation))
                let last = tokens[index].last
                index += 1
                if last == "," {
                    isJoined = true
                    break
                }
                if last.map({ ".!?".contains($0) }) ?? false { break }
            }
            let spoken = name.joined(separator: " ")
            guard !spoken.isEmpty, let action = InstantCommands.action(for: "open " + spoken) else { return nil }
            switch action {
            case .openApp, .openSite: break
            default: return nil
            }
            opens.append(SpokenOpen(name: spoken, action: action, isComplete: true))
            var isAwaitingName = false
            while index < words.count, SpokenOpens.connectors.contains(words[index]) {
                if words[index] != "please" { isAwaitingName = true }
                index += 1
            }
            // "open Chrome and" has been cut off.
            if isAwaitingName {
                if index == words.count { return nil }
                isJoined = true
            }
        }
        return opens.count > 1 ? opens : nil
    }
}
