import Foundation
import SwoopShared

/// Finds a request for a particular model in what the user said, such as "use opus to tidy this up".
public enum ModelPhrase {
    /// The model asked for, and the request without those words. Nil when no model was clearly named.
    public static func parse(_ text: String) -> (choice: ModelChoice, remaining: String)? {
        let range = NSRange(text.startIndex..., in: text)
        if auto?.firstMatch(in: text, range: range) != nil { return (.auto, "") }
        for (pattern, isSuffix) in [(prefix, false), (suffix, true)] {
            guard let match = pattern?.firstMatch(in: text, range: range),
                  let whole = Range(match.range, in: text) else { continue }
            for group in 1..<match.numberOfRanges {
                guard let named = Range(match.range(at: group), in: text),
                      let tier = ModelTier(rawValue: text[named].lowercased()) else { continue }
                let phrase = text[whole].lowercased()
                var remaining = text
                remaining.removeSubrange(whole)
                // "Write a poem, use haiku" is about the poem.
                if isSuffix, tier != .opus, !phrase.contains("model"), !phrase.contains("claude"),
                   literary?.firstMatch(in: remaining, range: NSRange(remaining.startIndex..., in: remaining)) != nil {
                    continue
                }
                return (.fixed(tier), remaining.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return nil
    }

    /// A model name, with a version number if one was said.
    private static let name = "(?:the\\s+|claude\\s+)*(haiku|sonnet|opus|fable)(?![\\w'\u{2019}-])(?:\\s+\\d+(?:\\.\\d+)*)?"
    private static let opening = "^\\s*(?:(?:(?:hey|ok|okay)\\s+)?swoop[,.!]?\\s+|please\\s+)*"
    /// Words that can start a request straight after a model name. Any other word means the name was not a model.
    private static let verbs = "(?:for|open|close|quit|click|press|tap|type|write|enter|fill|scroll|go|find|search|look"
        + "|play|pause|make|create|add|set|change|rename|move|copy|paste|delete|remove|select|send|reply|show|tell"
        + "|check|read|fix|help|clean|tidy|sort|turn|start|stop|save|print|summari[sz]e|explain"
        + "|figure|work\\s+out|debug|troubleshoot|investigate|analy[sz]e|compare|research|plan|reorgani[sz]e|think"
        + "|what|why|how|where)"

    private static let auto = regex(
        opening + "(?:use|switch\\s+to)\\s+auto(?:matic)?(?:\\s+(?:model|mode))?(?:\\s+please)?\\s*[.!]?\\s*$"
    )
    private static let prefix = regex(
        opening + "(?:use|using|with|switch\\s+to|ask)\\s+" + name + "(?:\\s+model)?(?:,?\\s+please)?"
            + "(?:(?:\\s+for\\s+(?:this|that|now)(?:\\s+(?:one|task))?)?"
            + "(?:\\s*[,:;.!]+\\s*(?:(?:to|and\\s+then|and|then)\\s+)?|\\s*$|\\s+(?:to|and\\s+then|and|then)\\s+)"
            + "|\\s+(?=" + verbs + "\\b))"
    )
    private static let suffix = regex(
        "(?:(?:[,.;]\\s*(?:and\\s+|please\\s+)?|\\s+and\\s+)use\\s+" + name + "(?:\\s+model)?"
            + "|\\s+(?:using|with)\\s+" + name + "\\s+model)"
            + "(?:,?\\s+please)?(?:\\s+for\\s+this)?\\s*[.!]?\\s*$"
    )
    private static let literary = regex(
        "\\b(?:poems?|poetry|verses?|rhymes?|stor(?:y|ies)|lyrics?|limericks?|literary)\\b"
    )

    /// True for "use opus for this": the model is meant for one task only.
    static func isForOneTask(_ text: String) -> Bool {
        text.range(of: "\\bfor\\s+(?:this|that)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}
