import Foundation

/// "Stop listening" or "microphone off", said to the microphone that the button turned on.
///
/// It counts only at the end, and only as a sentence of its own: alone, after "and", "then" and the like, or after a
/// pause. "Tell Sam to stop listening" stays as it is.
enum StopListening {
    enum Reading: Equatable {
        case no
        /// Turn the microphone off. `rest` is what was said before, which may be empty.
        case yes(rest: String)
        /// Turn it off, but the user has to check the words: they may be part of a text, or were being taken back.
        case unsure
    }

    private static let phrases = [["stop", "listening"], ["microphone", "off"]]
    private static let connectors: Set<String> = ["and", "then", "please", "ok", "okay", "um", "uh"]
    private static let doubts: Set<String> = ["no", "actually", "wait"]
    /// Calls off what was said before.
    private static let callOffs = [
        ["never", "mind"], ["nevermind"], ["cancel"], ["cancel", "that"], ["forget", "it"], ["scratch", "that"],
    ]
    /// After one of these, what follows may be something to write down.
    private static let dictation: Set<String> = [
        "say", "saying", "says", "write", "type", "reply", "respond", "tell", "ask", "message", "text", "note", "dictate",
        "called", "titled", "named", "email", "send", "put", "add",
    ]

    /// `settled` is what had been heard when the user last paused.
    static func read(_ text: String, settled: String) -> Reading {
        var tokens = text.split(whereSeparator: \.isWhitespace).map { String($0) }
        while let last = tokens.last, plain(last) == "please" { tokens.removeLast() }
        let said = tokens.map { plain($0) }
        guard let phrase = phrases.first(where: { said.suffix($0.count).elementsEqual($0) }) else { return .no }
        tokens.removeLast(phrase.count)
        let isAfterPause = tokens.map { plain($0) } == words(settled)
        var isJoined = false
        while let last = tokens.last, connectors.contains(plain(last)) {
            tokens.removeLast()
            isJoined = true
        }
        let left = tokens.map { plain($0) }
        // "No, stop listening" takes nothing back when nothing came before it.
        let matter = Array(left.drop(while: { doubts.contains($0) || connectors.contains($0) }))
        guard let last = matter.last else { return .yes(rest: "") }
        let rest = tokens.joined(separator: " ")
        // "Cancel, stop listening" is a command like any other.
        if callOffs.contains(matter) { return .yes(rest: rest) }
        let isTakenBack = doubts.contains(last) || callOffs.contains { matter.suffix($0.count).elementsEqual($0) }
        guard isAfterPause || isJoined || isTakenBack else { return .no }
        if isTakenBack || matter.contains(where: { dictation.contains($0) }) { return .unsure }
        return .yes(rest: rest)
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { plain(String($0)) }
    }

    private static func plain(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }
}
