import Foundation
import SwoopShared

/// Reads one line of the model's reply. The format is described in `CommandProtocol.systemPrompt`.
public enum CommandReader {
    /// The command on the line, or nil when anything at all about the line is not as expected.
    public static func read(_ line: String) -> ModelCommand? {
        guard line.utf8.count <= ActionLimits.longestLine, let fields = FlatJSON.object(from: line) else { return nil }
        var parser = Fields(fields)
        guard let name = parser.string("cmd"), let command = command(named: name, &parser) else { return nil }
        return parser.isEmpty ? command : nil
    }

    private static func command(named name: String, _ fields: inout Fields) -> ModelCommand? {
        switch name {
        case "look":
            return .look
        case "say":
            return fields.prose("text", longest: ActionLimits.longestAnswer).map { .say($0) }
        case "done":
            guard fields.has("text") else { return .done(nil) }
            return fields.prose("text", longest: ActionLimits.longestAnswer).map { .done($0) }
        case "escalate":
            return fields.prose("reason", longest: ActionLimits.longestReason).map { .escalate(reason: $0) }
        default:
            return actionCommand(named: name, &fields)
        }
    }

    private static func actionCommand(named name: String, _ fields: inout Fields) -> ModelCommand? {
        var hint: RiskKind?
        if fields.has("risk") {
            guard let text = fields.string("risk"), let kind = RiskKind(rawValue: text) else { return nil }
            hint = kind
        }
        let action: Action
        switch name {
        case "click", "double_click", "right_click":
            guard let (target, label) = clickTarget(&fields) else { return nil }
            // The label the model read off the image has no place in `Action`, so its risk becomes the hint.
            if hint == nil, let label { hint = RiskWords.kind(of: PlainText(label)) }
            action = .click(target: target, button: name == "right_click" ? .right : .left, count: name == "double_click" ? 2 : 1)
        case "type":
            guard let text = fields.string("text") else { return nil }
            action = .type(text: text)
        case "key":
            guard let keys = fields.string("keys"), let stroke = KeyNames.parse(keys) else { return nil }
            action = .key(stroke)
        case "scroll":
            guard let text = fields.string("direction"), let direction = ScrollDirection(rawValue: text) else { return nil }
            var amount = InstantCommands.scrollAmount
            if fields.has("amount") {
                guard let given = fields.integer("amount") else { return nil }
                amount = given
            }
            action = .scroll(direction: direction, amount: amount, target: nil)
        case "open":
            guard let app = fields.string("app") else { return nil }
            action = .openApp(name: app)
        case "quit":
            guard let app = fields.string("app") else { return nil }
            action = .quitApp(name: app)
        case "wait":
            guard let seconds = fields.number("seconds") else { return nil }
            action = .wait(seconds: seconds)
        default:
            return nil
        }
        return ActionLimits.checked(action).map { .action($0, riskHint: hint) }
    }

    private static func clickTarget(_ fields: inout Fields) -> (ClickTarget, label: String?)? {
        if fields.has("id") {
            guard let id = fields.integer("id") else { return nil }
            return (.element(id: id), nil)
        }
        guard let x = fields.number("x"), let y = fields.number("y"),
              let label = fields.prose("label", longest: ActionLimits.longestLabel),
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (.imagePoint(x: x, y: y), label)
    }

    /// Fields are removed as they are read, so anything left over is unknown.
    private struct Fields {
        private var values: [String: FlatJSON.Value]

        init(_ values: [String: FlatJSON.Value]) { self.values = values }

        var isEmpty: Bool { values.isEmpty }

        func has(_ key: String) -> Bool { values[key] != nil }

        mutating func string(_ key: String) -> String? {
            guard case let .string(text)? = values.removeValue(forKey: key) else { return nil }
            return text
        }

        mutating func prose(_ key: String, longest: Int) -> String? {
            guard let text = string(key), ActionLimits.isValidProse(text, longest: longest) else { return nil }
            return text
        }

        mutating func number(_ key: String) -> Double? {
            guard case let .number(number, _)? = values.removeValue(forKey: key) else { return nil }
            return number
        }

        mutating func integer(_ key: String) -> Int? {
            guard case let .number(number, isInteger)? = values.removeValue(forKey: key), isInteger else { return nil }
            return Int(exactly: number)
        }
    }
}

/// Reads a whole reply, line by line. After the first bad line nothing more is ever returned.
public struct ReplyReader: Sendable {
    public enum Line: Equatable, Sendable {
        /// Something to do.
        case command(ModelCommand)
        /// A blank line. Nothing to do; keep reading.
        case blank
        /// The reply is broken at or before this line. Run nothing more from it.
        case broken
        /// The reply already ended with "done", "look" or "escalate". Run nothing more from it.
        case afterEnd
    }

    /// True once a bad line has been seen.
    public private(set) var isBroken = false
    /// True once "done", "look" or "escalate" has been read.
    public private(set) var hasEnded = false

    public init() {}

    public mutating func read(_ line: String) -> Line {
        if isBroken { return .broken }
        if hasEnded { return .afterEnd }
        if line.unicodeScalars.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }) { return .blank }
        guard let command = CommandReader.read(line) else {
            isBroken = true
            return .broken
        }
        switch command {
        case .done, .look, .escalate: hasEnded = true
        case .action, .say: break
        }
        return .command(command)
    }
}
