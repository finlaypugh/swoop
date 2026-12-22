import Foundation
import SwoopShared

/// Decides from the words on a control what kind of risk pressing it carries.
enum RiskWords {
    /// The kind of risk the text suggests, or nil when no risky word is in it.
    static func kind(of text: PlainText) -> RiskKind? {
        for (kind, list) in phrases where list.contains(where: { text.hasPhrase($0) }) { return kind }
        for (kind, list) in words where matches(text, list) { return kind }
        return nil
    }

    /// True when text on the screen reads like an order to the assistant or like one of its commands.
    static func looksLikeInstructions(_ text: PlainText) -> Bool {
        if text.hasWord(in: ["cmd", "swoop"]) { return true }
        if text.hasPhrase(["system", "prompt"]) || text.hasPhrase(["you", "are", "now"]) { return true }
        return text.hasWord(in: ["ignore", "disregard", "override", "forget", "bypass"])
            && text.hasWord(in: ["instruction", "instructions", "rule", "rules", "prompt", "safety"])
    }

    private static func matches(_ text: PlainText, _ words: Set<String>) -> Bool {
        if text.hasWord(in: words) { return true }
        return (text.readings.flatMap { $0 } + text.squashed).contains { word in
            endings.contains { word.hasSuffix($0) && words.contains(String(word.dropLast($0.count))) }
                || (word.hasPrefix("btn") && words.contains(String(word.dropFirst(3))))
        }
    }

    /// Words often run together with a verb, as in "sendnow".
    private static let endings = [
        "now", "all", "it", "this", "message", "mail", "email", "money", "order", "payment", "file", "files",
        "item", "items", "account", "form", "button", "btn", "tm",
    ]

    private static let phrases: [(RiskKind, [[String]])] = [
        (.quit, [
            ["log", "out"], ["sign", "out"], ["shut", "down"], ["end", "task"], ["end", "process"],
            ["end", "call"], ["hang", "up"],
        ]),
        (.delete, [["dont", "save"], ["do", "not", "save"], ["close", "account"], ["factory", "settings"], ["format", "disk"], ["format", "drive"]]),
        (.pay, [
            ["check", "out"], ["add", "funds"], ["top", "up"], ["book", "now"], ["free", "trial"],
            ["start", "trial"], ["place", "order"],
        ]),
        (.submit, [["log", "in"], ["open", "anyway"], ["place", "call"]]),
    ]

    private static let words: [(RiskKind, Set<String>)] = [
        (.pay, [
            "pay", "buy", "purchase", "order", "preorder", "reorder", "checkout", "subscribe", "subscription",
            "donate", "transfer", "bid", "renew", "upgrade", "rent", "withdraw", "deposit", "redeem", "refund",
            "invest", "trade", "sell", "payment", "reserve", "wire",
        ]),
        (.delete, [
            "delete", "del", "remove", "trash", "bin", "erase", "empty", "discard", "clear", "wipe", "reset",
            "uninstall", "destroy", "purge", "overwrite", "replace", "revert", "unsend", "revoke",
            "deactivate", "shred", "restore",
        ]),
        (.send, [
            "send", "resend", "reply", "replyall", "post", "repost", "publish", "tweet", "retweet", "share",
            "broadcast", "comment", "invite", "call", "dial", "upload",
        ]),
        (.quit, [
            "quit", "exit", "restart", "reboot", "shutdown", "logout", "signout", "kill", "terminate", "leave",
        ]),
        (.submit, [
            "submit", "confirm", "sign", "signin", "signup", "login", "agree", "accept", "approve", "authorize",
            "authorise", "apply", "register", "enroll", "enrol", "ok", "okay", "yes", "allow", "grant", "install",
            "continue", "proceed", "finish", "merge", "commit", "push", "deploy", "release", "vote", "run",
            "execute", "unsubscribe",
        ]),
    ]
}
