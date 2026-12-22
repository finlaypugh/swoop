import Foundation
import SwoopShared
import XCTest
@testable import SwoopBrain

/// Hand-written stream-json lines with invented ids. None of this was recorded.
enum Fixture {
    static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    static func event(_ event: [String: Any]) -> String {
        json(["type": "stream_event", "event": event, "session_id": "made-up-1", "parent_tool_use_id": NSNull()])
    }

    static let start = event(["type": "message_start", "message": ["id": "made-up-2", "content": [String]()] as [String: Any]])
    static let blockStart = event([
        "type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""],
    ])
    static let blockStop = event(["type": "content_block_stop", "index": 0])

    static func delta(_ text: String) -> String {
        event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": text]])
    }

    static func stop(_ reason: String) -> String {
        event(["type": "message_delta", "delta": ["stop_reason": reason]])
    }

    static func result(_ text: String = "") -> String {
        json(["type": "result", "subtype": "success", "is_error": false, "result": text])
    }

    static func errorResult(_ text: String, status: Int? = nil) -> String {
        var object: [String: Any] = ["type": "result", "subtype": "success", "is_error": true, "result": text]
        if let status {
            object["api_error_status"] = status
        } else {
            object["api_error_status"] = NSNull()
        }
        return json(object)
    }

    /// A whole normal reply.
    static func reply(_ deltas: String...) -> String {
        start + blockStart + deltas.map(delta).joined() + blockStop + stop("end_turn") + result(deltas.joined())
    }
}

/// A process that answers from a script, on the calling thread, so tests never wait.
final class FakeProcess: BrainProcess, @unchecked Sendable {
    let tier: ModelTier
    private let lock = NSLock()
    private var replies: [String]
    private var sent: [Data] = []
    private var stopped = false
    private let onOutput: @Sendable (Data) -> Void
    private let onExit: @Sendable () -> Void

    init(
        tier: ModelTier,
        replies: [String],
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) {
        self.tier = tier
        self.replies = replies
        self.onOutput = onOutput
        self.onExit = onExit
    }

    var messages: [Data] { lock.withLock { sent } }
    var isTerminated: Bool { lock.withLock { stopped } }

    func write(_ data: Data) {
        let reply: String? = lock.withLock {
            sent.append(data)
            return replies.isEmpty ? nil : replies.removeFirst()
        }
        if let reply { output(reply) }
    }

    func terminate() { lock.withLock { stopped = true } }
    func output(_ text: String) { onOutput(Data(text.utf8)) }
    func exit() { onExit() }

    /// The text part of a message this process was sent.
    func text(_ index: Int) -> String {
        guard messages.indices.contains(index) else { return "" }
        return contentBlocks(messages[index]).compactMap { $0["text"] as? String }.joined()
    }
}

func contentBlocks(_ message: Data) -> [[String: Any]] {
    let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any]
    return (object?["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
}

final class FakeLauncher: ProcessLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [[String]]
    private var started: [FakeProcess] = []
    private var error: BrainError?

    /// One list of replies per process, in launch order.
    init(_ scripts: [[String]] = [], error: BrainError? = nil) {
        self.scripts = scripts
        self.error = error
    }

    var processes: [FakeProcess] { lock.withLock { started } }

    func launch(
        tier: ModelTier,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) throws -> BrainProcess {
        try lock.withLock {
            if let error { throw error }
            let replies = scripts.isEmpty ? [] : scripts.removeFirst()
            let process = FakeProcess(tier: tier, replies: replies, onOutput: onOutput, onExit: onExit)
            started.append(process)
            return process
        }
    }
}

/// Reads a stream to its end.
func collect(_ stream: AsyncThrowingStream<String, Error>) async -> (lines: [String], error: Error?) {
    var lines: [String] = []
    do {
        for try await line in stream { lines.append(line) }
        return (lines, nil)
    } catch {
        return (lines, error)
    }
}

let area = ScreenRect(x: 0, y: 0, width: 10, height: 10)
