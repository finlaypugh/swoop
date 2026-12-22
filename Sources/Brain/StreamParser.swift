import Foundation
import SwoopShared

/// Splits bytes into lines, however they were chunked. Refuses lines above a size limit.
struct LineBuffer {
    let limit: Int
    private var pending: [UInt8] = []

    init(limit: Int) {
        self.limit = limit
    }

    /// Adds bytes. Returns the lines they complete, and whether a line went over the limit.
    mutating func append<Bytes: Sequence>(_ bytes: Bytes) -> (lines: [[UInt8]], overflow: Bool)
    where Bytes.Element == UInt8 {
        var lines: [[UInt8]] = []
        for byte in bytes {
            if byte == 0x0A {
                lines.append(pending)
                pending.removeAll(keepingCapacity: true)
            } else if pending.count >= limit {
                return (lines, true)
            } else {
                pending.append(byte)
            }
        }
        return (lines, false)
    }

    /// Returns the unfinished line and empties the buffer.
    mutating func flush() -> [UInt8] {
        defer { pending.removeAll() }
        return pending
    }
}

/// Something read from the output of `claude`.
enum StreamEvent: Equatable {
    /// A complete line of the model's reply.
    case line(String)
    /// The reply is complete.
    case finished
    /// The reply must be abandoned. Nothing follows this.
    case failed(BrainError)
}

/// Turns the stream-json output of one `claude` process into reply lines. Pure: no input or output of its own.
///
/// Nothing is handed on until the program's start message has shown that it has no tools, no MCP servers and no API key.
struct StreamParser {
    /// Longest reply line, in bytes. Core refuses longer ones too.
    static let maxReplyLine = 65_536
    /// Longest line of stream-json, in bytes.
    static let maxStreamLine = 4 * 1024 * 1024
    /// Longest whole reply, in bytes.
    static let maxReply = 1024 * 1024

    /// What has been read of one reply.
    private struct Reply {
        var text: LineBuffer
        /// All text streamed so far.
        var streamed: [UInt8] = []
        /// A last line without a line break. It may be cut off, so it waits until the reply is known to have ended well.
        var held: [UInt8] = []
        var linesSent = 0
        var endedWell = false
        var reportedError = ""
        /// The program said during this reply that the usage limit was reached.
        var isLimitReached = false
        var resetsAt: Date?
    }

    let tier: ModelTier
    private let maxReplyLine: Int
    private var stream: LineBuffer
    private var reply: Reply
    private var isStartChecked = false
    /// True when the start message showed that the program is not safe to use, or it never came.
    private(set) var wasStartRefused = false
    private var isDead = false

    init(
        tier: ModelTier,
        maxReplyLine: Int = StreamParser.maxReplyLine,
        maxStreamLine: Int = StreamParser.maxStreamLine
    ) {
        self.tier = tier
        self.maxReplyLine = maxReplyLine
        stream = LineBuffer(limit: maxStreamLine)
        reply = Reply(text: LineBuffer(limit: maxReplyLine))
    }

    /// Reads a chunk of output.
    mutating func feed(_ data: Data) -> [StreamEvent] {
        guard !isDead else { return [] }
        var events: [StreamEvent] = []
        let (lines, overflow) = stream.append(data)
        for line in lines {
            events += read(line)
            if case .failed(let error)? = events.last {
                isDead = true
                wasStartRefused = !isStartChecked && [.unsafeStart, .apiKeyInUse, .toolUse].contains(error)
                return events
            }
        }
        if overflow {
            isDead = true
            events.append(.failed(.oversizeLine))
        }
        return events
    }

    private mutating func read(_ line: [UInt8]) -> [StreamEvent] {
        if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { return [] }
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            return [.failed(.brokenStream)]
        }
        // Output that belongs to a tool call can only exist if a tool ran.
        if let parent = object["parent_tool_use_id"], !(parent is NSNull) { return [.failed(.toolUse)] }
        switch object["type"] as? String {
        case "stream_event":
            guard isStartChecked else { return [.failed(.unsafeStart)] }
            return readPartial(object["event"] as? [String: Any] ?? [:])
        case "assistant", "user":
            if let error = object["error"] as? String { reply.reportedError = error }
            return checkMessage(object["message"])
        case "control_request":
            return [.failed(.toolUse)]
        case "system":
            return readSystem(object)
        case "rate_limit_event":
            readLimit(object["rate_limit_info"] as? [String: Any] ?? [:])
            return []
        case "error":
            return [.failed(.failed(status: nil))]
        case "result":
            return readResult(object)
        default:
            return []
        }
    }

    private mutating func readSystem(_ object: [String: Any]) -> [StreamEvent] {
        guard object["subtype"] as? String == "init" else { return [] }
        isStartChecked = false
        guard let tools = object["tools"] as? [Any], let servers = object["mcp_servers"] as? [Any] else {
            return [.failed(.unsafeStart)]
        }
        guard tools.isEmpty, servers.isEmpty else { return [.failed(.toolUse)] }
        // "none" and "oauth" mean the user's own sign-in. Anything else is a key that is billed.
        guard let source = object["apiKeySource"], !(source is NSNull) else { return [.failed(.unsafeStart)] }
        guard let name = source as? String, name == "none" || name == "oauth" else { return [.failed(.apiKeyInUse)] }
        isStartChecked = true
        return []
    }

    private mutating func readLimit(_ info: [String: Any]) {
        reply.isLimitReached = info["status"] as? String == "rejected"
        let seconds = info["resetsAt"] as? Double ?? 0
        reply.resetsAt = seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    /// A message may hold plain text or a list of blocks. A list with anything unreadable in it could hide a tool call.
    private func checkMessage(_ message: Any?) -> [StreamEvent] {
        let content = (message as? [String: Any])?["content"]
        if content is String { return [] }
        guard let blocks = content as? [Any] else { return [.failed(.brokenStream)] }
        for block in blocks {
            guard let type = (block as? [String: Any])?["type"] as? String else { return [.failed(.brokenStream)] }
            if type.contains("tool") { return [.failed(.toolUse)] }
        }
        return []
    }

    private mutating func readPartial(_ event: [String: Any]) -> [StreamEvent] {
        switch event["type"] as? String {
        case "message_start":
            // A second start means the program is retrying. Commands may already have run, so do not run them twice.
            if reply.linesSent > 0 { return [.failed(.replyRestarted)] }
            startReply()
            return []
        case "content_block_start":
            guard let block = event["content_block"] as? [String: Any], let type = block["type"] as? String else {
                return [.failed(.brokenStream)]
            }
            if type.contains("tool") { return [.failed(.toolUse)] }
            // Another block means the one before it was complete.
            return releaseHeld() + (type == "text" ? addText(block["text"]) : [])
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            switch delta["type"] as? String {
            case "text_delta": return addText(delta["text"])
            case "input_json_delta": return [.failed(.toolUse)]
            default: return []
            }
        case "content_block_stop":
            holdLastLine()
            return []
        case "message_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            return readStop(delta["stop_reason"])
        case "error":
            return [.failed(.failed(status: nil))]
        default:
            return []
        }
    }

    /// Only a clearly normal end releases the last line.
    private mutating func readStop(_ value: Any?) -> [StreamEvent] {
        guard let value, !(value is NSNull) else { return [] }
        switch value as? String {
        case "end_turn", "stop_sequence":
            reply.endedWell = true
            holdLastLine()
            return releaseHeld()
        case "tool_use": return [.failed(.toolUse)]
        case "refusal": return [.failed(.refused)]
        case "model_context_window_exceeded": return [.failed(.contextFull)]
        default: return [.failed(.replyCutShort)]
        }
    }

    private mutating func readResult(_ object: [String: Any]) -> [StreamEvent] {
        let result = object["result"] as? String ?? ""
        // Anything but a clear success counts as a failure.
        guard object["is_error"] as? Bool == false, object["subtype"] as? String == "success" else {
            return [.failed(classify(message: result, status: object["api_error_status"] as? Int))]
        }
        guard isStartChecked else { return [.failed(.unsafeStart)] }

        var events: [StreamEvent] = []
        if reply.streamed.isEmpty {
            events += addText(result)
            if case .failed? = events.last { return events }
        } else if !matchesStreamed(result) {
            // The program replaced the reply with another one after part of it had been streamed.
            return [.failed(.replyRestarted)]
        }
        events += readStop(object["stop_reason"])
        if case .failed? = events.last { return events }
        guard reply.endedWell else { return [.failed(.replyCutShort)] }
        guard reply.linesSent > 0 else { return [.failed(.emptyReply)] }
        events.append(.finished)
        startReply()
        return events
    }

    /// The result repeats the last block of text, which is where the streamed text must end.
    private func matchesStreamed(_ result: String) -> Bool {
        let streamed = String(decoding: reply.streamed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? streamed.isEmpty : streamed.hasSuffix(result)
    }

    private mutating func startReply() {
        reply = Reply(text: LineBuffer(limit: maxReplyLine))
    }

    private mutating func addText(_ value: Any?) -> [StreamEvent] {
        guard let string = value as? String, !string.isEmpty else { return [] }
        reply.streamed += Array(string.utf8)
        guard reply.streamed.count <= Self.maxReply else { return [.failed(.oversizeLine)] }
        let (lines, overflow) = reply.text.append(string.utf8)
        var events: [StreamEvent] = []
        for line in lines { events += emit(line) }
        if overflow { events.append(.failed(.oversizeLine)) }
        return events
    }

    private mutating func holdLastLine() {
        let rest = reply.text.flush()
        if !rest.isEmpty { reply.held = rest }
    }

    private mutating func releaseHeld() -> [StreamEvent] {
        let line = reply.held
        reply.held = []
        return emit(line)
    }

    private mutating func emit(_ bytes: [UInt8]) -> [StreamEvent] {
        let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return [] }
        reply.linesSent += 1
        return [.line(line)]
    }

    /// Works out what kind of error the program reported.
    private func classify(message: String, status: Int?) -> BrainError {
        let code = reply.reportedError
        let text = message.lowercased()
        func has(_ phrases: String...) -> Bool { phrases.contains { text.contains($0) } }

        if code == "authentication_failed" || status == 401
            || has("not logged in", "run /login", "invalid api key", "oauth token") {
            return .notSignedIn
        }
        // Hiding a model lasts, so it takes a clear code, or this model's name along with words about access.
        if code == "model_not_found"
            || (has(tier.rawValue) && has("may not exist", "not have access", "not available with", "not available on")) {
            return .modelUnavailable(tier)
        }
        if has("prompt is too long", "context window", "context limit") { return .contextFull }
        if code == "billing_error" || status == 402 || has("credit balance", "usage credits") { return .billingProblem }
        if reply.isLimitReached || has("usage limit", "hit your limit", "limit reached") {
            return .usageLimit(resetsAt: reply.resetsAt)
        }
        if code == "rate_limit" || status == 429 || has("rate limit") { return .rateLimited }
        if status == 529 || has("overloaded") { return .overloaded }
        if has("connection error", "unable to connect", "could not connect", "enotfound", "econnrefused", "fetch failed") {
            return .offline
        }
        return .failed(status: status)
    }
}
