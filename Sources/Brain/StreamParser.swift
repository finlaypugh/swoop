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
struct StreamParser {
    /// Longest reply line, in bytes.
    static let maxReplyLine = 32 * 1024
    /// Longest line of stream-json, in bytes.
    static let maxStreamLine = 4 * 1024 * 1024

    let tier: ModelTier
    private var stream: LineBuffer
    private var text: LineBuffer
    private var sawText = false
    private var linesSent = 0
    private var reportedError = ""
    private var isDead = false

    init(tier: ModelTier, maxReplyLine: Int = StreamParser.maxReplyLine, maxStreamLine: Int = StreamParser.maxStreamLine) {
        self.tier = tier
        stream = LineBuffer(limit: maxStreamLine)
        text = LineBuffer(limit: maxReplyLine)
    }

    /// Reads a chunk of output.
    mutating func feed(_ data: Data) -> [StreamEvent] {
        guard !isDead else { return [] }
        var events: [StreamEvent] = []
        let (lines, overflow) = stream.append(data)
        for line in lines {
            events += read(line)
            if case .failed? = events.last {
                isDead = true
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
        if object["parent_tool_use_id"] is String { return [.failed(.toolUse)] }
        switch object["type"] as? String {
        case "stream_event":
            return readPartial(object["event"] as? [String: Any] ?? [:])
        case "assistant", "user":
            if let error = object["error"] as? String { reportedError = error }
            return hasTool(object["message"]) ? [.failed(.toolUse)] : []
        case "control_request":
            return [.failed(.toolUse)]
        case "system":
            let tools = object["tools"] as? [Any] ?? []
            return tools.isEmpty ? [] : [.failed(.toolUse)]
        case "error":
            return [.failed(.failed(status: nil))]
        case "result":
            return readResult(object)
        default:
            return []
        }
    }

    private mutating func readPartial(_ event: [String: Any]) -> [StreamEvent] {
        switch event["type"] as? String {
        case "message_start":
            // A second start means the program is retrying. Commands may already have run, so do not run them twice.
            if linesSent > 0 { return [.failed(.replyRestarted)] }
            _ = text.flush()
            return []
        case "content_block_start":
            let block = event["content_block"] as? [String: Any] ?? [:]
            if isTool(block) { return [.failed(.toolUse)] }
            return block["type"] as? String == "text" ? addText(block["text"]) : []
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            switch delta["type"] as? String {
            case "text_delta": return addText(delta["text"])
            case "input_json_delta": return [.failed(.toolUse)]
            default: return []
            }
        case "content_block_stop":
            return flushText()
        case "message_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            switch delta["stop_reason"] as? String {
            case "tool_use": return [.failed(.toolUse)]
            case "max_tokens", "model_context_window_exceeded": return [.failed(.replyCutShort)]
            case "refusal": return [.failed(.refused)]
            default: return []
            }
        case "error":
            return [.failed(.failed(status: nil))]
        default:
            return []
        }
    }

    private mutating func readResult(_ object: [String: Any]) -> [StreamEvent] {
        let result = object["result"] as? String ?? ""
        // Anything but a clear success counts as a failure.
        guard object["is_error"] as? Bool == false, object["subtype"] as? String == "success" else {
            let status = object["api_error_status"] as? Int
            return [.failed(Self.classify(code: reportedError, message: result, status: status, tier: tier))]
        }
        var events: [StreamEvent] = []
        if !sawText { events += addText(result) }
        if case .failed? = events.last { return events }
        events += flushText()
        events.append(.finished)
        sawText = false
        linesSent = 0
        reportedError = ""
        return events
    }

    private mutating func addText(_ value: Any?) -> [StreamEvent] {
        guard let string = value as? String, !string.isEmpty else { return [] }
        sawText = true
        let (lines, overflow) = text.append(string.utf8)
        var events = lines.flatMap { emit($0) }
        if overflow { events.append(.failed(.oversizeLine)) }
        return events
    }

    private mutating func flushText() -> [StreamEvent] {
        emit(text.flush())
    }

    private mutating func emit(_ bytes: [UInt8]) -> [StreamEvent] {
        let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return [] }
        linesSent += 1
        return [.line(line)]
    }

    private func hasTool(_ message: Any?) -> Bool {
        let content = (message as? [String: Any])?["content"] as? [[String: Any]] ?? []
        return content.contains(where: isTool)
    }

    private func isTool(_ block: [String: Any]) -> Bool {
        (block["type"] as? String ?? "").contains("tool")
    }

    /// Works out what kind of error the program reported.
    static func classify(code: String, message: String, status: Int?, tier: ModelTier) -> BrainError {
        let text = message.lowercased()
        func has(_ phrases: String...) -> Bool { phrases.contains { text.contains($0) } }

        if code == "authentication_failed" || status == 401
            || has("not logged in", "run /login", "invalid api key", "oauth token") {
            return .notSignedIn
        }
        if code == "model_not_found" || status == 404
            || (has("model", tier.rawValue)
                && has("may not exist", "not have access", "not available", "not_found", "not found")) {
            return .modelUnavailable(tier)
        }
        if code == "rate_limit" || code == "billing_error" || status == 429
            || has("usage limit", "hit your limit", "limit reached", "rate limit", "credits") {
            return .usageLimit
        }
        return .failed(status: status)
    }
}
