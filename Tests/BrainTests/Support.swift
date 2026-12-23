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

    /// The program's start message.
    static func setUp(tools: [String] = [], servers: [String] = [], key: String = "none") -> String {
        json(["type": "system", "subtype": "init", "tools": tools, "mcp_servers": servers, "apiKeySource": key])
    }

    static let messageStart = event([
        "type": "message_start", "message": ["id": "made-up-2", "content": [String]()] as [String: Any],
    ])
    static let start = setUp() + messageStart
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

    static func result(_ text: String = "", stop: String = "end_turn") -> String {
        json(["type": "result", "subtype": "success", "is_error": false, "result": text, "stop_reason": stop])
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

/// A process that answers from a script, on the client's own queue or on another thread.
final class FakeProcess: BrainProcess, @unchecked Sendable {
    /// A reply that makes the process end without output.
    static let exits = "exits"

    let tier: ModelTier
    private let lock = NSLock()
    private var replies: [String]
    private var sent: [Data] = []
    private var stopped = false
    private var waited = false
    private let thread: DispatchQueue?
    private let onOutput: @Sendable (Data) -> Void
    private let onExit: @Sendable (Int32?) -> Void

    init(
        tier: ModelTier,
        replies: [String],
        thread: DispatchQueue?,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32?) -> Void
    ) {
        self.tier = tier
        self.replies = replies
        self.thread = thread
        self.onOutput = onOutput
        self.onExit = onExit
    }

    var messages: [Data] { lock.withLock { sent } }
    var isTerminated: Bool { lock.withLock { stopped } }
    var wasWaitedFor: Bool { lock.withLock { waited } }

    func write(_ data: Data) {
        let reply: String? = lock.withLock {
            sent.append(data)
            return replies.isEmpty ? nil : replies.removeFirst()
        }
        guard let reply else { return }
        if reply == Self.exits { return exit(code: 4) }
        if let thread {
            thread.async { self.output(reply) }
        } else {
            output(reply)
        }
    }

    func terminate() { lock.withLock { stopped = true } }
    func waitForExit(seconds: Double) { lock.withLock { waited = true } }
    func output(_ text: String) { onOutput(Data(text.utf8)) }
    func exit(code: Int32? = nil) { onExit(code) }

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
    private let error: BrainError?
    private let thread: DispatchQueue?

    /// One list of replies per process, in launch order.
    init(_ scripts: [[String]] = [], error: BrainError? = nil, thread: DispatchQueue? = nil) {
        self.scripts = scripts
        self.error = error
        self.thread = thread
    }

    var processes: [FakeProcess] { lock.withLock { started } }

    func launch(
        tier: ModelTier,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32?) -> Void
    ) throws -> BrainProcess {
        try lock.withLock {
            if let error { throw error }
            let replies = scripts.isEmpty ? [] : scripts.removeFirst()
            let process = FakeProcess(
                tier: tier, replies: replies, thread: thread, onOutput: onOutput, onExit: onExit
            )
            started.append(process)
            return process
        }
    }
}

/// Keeps delayed work until the test runs it.
final class FakeTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable () -> Void] = []

    func add(_ work: @escaping @Sendable () -> Void) { lock.withLock { waiting.append(work) } }

    /// Runs everything that is waiting now.
    func fire() {
        let due: [@Sendable () -> Void] = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        for work in due { work() }
    }
}

typealias Reply = (lines: [String], error: Error?)

struct TookTooLong: Error {}

/// Resumes a continuation with whichever answer comes first.
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Reply, Never>?

    init(_ continuation: CheckedContinuation<Reply, Never>) { self.continuation = continuation }

    func give(_ reply: Reply) {
        let waiting: CheckedContinuation<Reply, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: reply)
    }
}

/// Runs a reader with a time limit, so that a hang fails the test instead of blocking the run.
func limited(_ read: @escaping @Sendable () async -> Reply) async -> Reply {
    await withCheckedContinuation { continuation in
        let first = FirstAnswer(continuation)
        Task { first.give(await read()) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { first.give(([], TookTooLong())) }
    }
}

/// Reads a stream to its end with no time limit.
func drain(_ stream: AsyncThrowingStream<String, Error>) async -> Reply {
    var lines: [String] = []
    do {
        for try await line in stream { lines.append(line) }
        return (lines, nil)
    } catch {
        return (lines, error)
    }
}

/// Reads a stream to its end.
func collect(_ stream: AsyncThrowingStream<String, Error>) async -> Reply {
    await limited { await drain(stream) }
}

let area = ScreenRect(x: 0, y: 0, width: 10, height: 10)
