import SwoopShared
import XCTest
@testable import SwoopBrain

final class StreamParserTests: XCTestCase {
    private func parse(_ text: String, tier: ModelTier = .haiku) -> [StreamEvent] {
        var parser = StreamParser(tier: tier)
        return parser.feed(Data(text.utf8))
    }

    func testLineSplitAcrossDeltasArrivesWhenComplete() {
        var parser = StreamParser(tier: .haiku)
        XCTAssertEqual(parser.feed(Data((Fixture.start + Fixture.blockStart + Fixture.delta("{\"cmd\":")).utf8)), [])
        XCTAssertEqual(parser.feed(Data(Fixture.delta("\"look\"}\n{\"c").utf8)), [.line("{\"cmd\":\"look\"}")])
        XCTAssertEqual(parser.feed(Data(Fixture.delta("md\":\"done\"}").utf8)), [])
        XCTAssertEqual(parser.feed(Data(Fixture.blockStop.utf8)), [.line("{\"cmd\":\"done\"}")])
        XCTAssertEqual(parser.feed(Data(Fixture.result().utf8)), [.finished])
    }

    func testManyLinesInOneDelta() {
        XCTAssertEqual(parse(Fixture.reply("a\r\nb\n\n  \nc")), [.line("a"), .line("b"), .line("c"), .finished])
    }

    func testAnyByteChunkingGivesTheSameLines() {
        let bytes = Array(Fixture.reply("caf\u{E9} \u{1F600}\n", "two").utf8)
        for size in [1, 2, 3, 7, 64] {
            var parser = StreamParser(tier: .haiku)
            var events: [StreamEvent] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                events += parser.feed(Data(bytes[start..<min(start + size, bytes.count)]))
            }
            XCTAssertEqual(events, [.line("caf\u{E9} \u{1F600}"), .line("two"), .finished], "chunk size \(size)")
        }
    }

    func testUnknownEventsAreIgnored() {
        let noise = Fixture.json(["type": "something_new", "value": 1])
            + Fixture.json(["type": "system", "subtype": "init", "tools": [String]()])
            + Fixture.json(["type": "rate_limit_event"])
            + Fixture.event(["type": "ping"])
            + Fixture.event(["type": "content_block_delta", "delta": ["type": "thinking_delta", "thinking": "hm\n"]])
            + Fixture.event(["type": "content_block_start", "content_block": ["type": "thinking", "thinking": ""]])
            + "\n"
        XCTAssertEqual(parse(noise + Fixture.reply("a")), [.line("a"), .finished])
    }

    func testBrokenJSONFailsAndNothingFollows() {
        var parser = StreamParser(tier: .haiku)
        let text = Fixture.start + Fixture.delta("a\n") + "{\"type\":\"stream_ev\n" + Fixture.delta("b\n")
        XCTAssertEqual(parser.feed(Data(text.utf8)), [.line("a"), .failed(.brokenStream)])
        XCTAssertEqual(parser.feed(Data(Fixture.reply("c").utf8)), [])
        XCTAssertEqual(parse("[1,2]\n"), [.failed(.brokenStream)])
    }

    func testEveryKindOfToolUseFails() {
        let cases = [
            Fixture.event(["type": "content_block_start", "content_block": ["type": "tool_use", "name": "Bash"]]),
            Fixture.event(["type": "content_block_start", "content_block": ["type": "server_tool_use"]]),
            Fixture.event(["type": "content_block_delta", "delta": ["type": "input_json_delta", "partial_json": "{"]]),
            Fixture.stop("tool_use"),
            Fixture.json(["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Bash"]]]]),
            Fixture.json(["type": "user", "message": ["content": [["type": "tool_result"]]]]),
            Fixture.json(["type": "control_request", "request": ["subtype": "can_use_tool"]]),
            Fixture.json(["type": "system", "subtype": "init", "tools": ["Bash"]]),
            Fixture.json(["type": "stream_event", "parent_tool_use_id": "made-up-3", "event": ["type": "ping"]]),
        ]
        for text in cases {
            XCTAssertEqual(parse(text + Fixture.reply("a")), [.failed(.toolUse)], text)
        }
    }

    func testOversizeLinesFail() {
        var parser = StreamParser(tier: .haiku, maxReplyLine: 4)
        XCTAssertEqual(parser.feed(Data(Fixture.reply("ok\nabcde\nno").utf8)), [.line("ok"), .failed(.oversizeLine)])
        parser = StreamParser(tier: .haiku, maxStreamLine: 10)
        XCTAssertEqual(parser.feed(Data("{}\n{\"type\":\"long\"}".utf8)), [.failed(.oversizeLine)])
        parser = StreamParser(tier: .haiku, maxReplyLine: 4)
        XCTAssertEqual(parser.feed(Data(Fixture.result("abcde").utf8)), [.failed(.oversizeLine)])
    }

    func testRestartAfterLinesWereHandedOnFails() {
        XCTAssertEqual(
            parse(Fixture.start + Fixture.delta("a\n") + Fixture.start),
            [.line("a"), .failed(.replyRestarted)]
        )
    }

    func testRestartBeforeAnyLineStartsOver() {
        XCTAssertEqual(parse(Fixture.start + Fixture.delta("par") + Fixture.reply("a")), [.line("a"), .finished])
    }

    func testReplyThatEndsBadlyFails() {
        XCTAssertEqual(parse(Fixture.stop("max_tokens")), [.failed(.replyCutShort)])
        XCTAssertEqual(parse(Fixture.stop("refusal")), [.failed(.refused)])
        XCTAssertEqual(parse(Fixture.event(["type": "error"])), [.failed(.failed(status: nil))])
        XCTAssertEqual(parse(Fixture.json(["type": "error"])), [.failed(.failed(status: nil))])
    }

    func testResultTextIsUsedOnlyWhenNothingWasStreamed() {
        XCTAssertEqual(parse(Fixture.result("a\nb")), [.line("a"), .line("b"), .finished])
        XCTAssertEqual(parse(Fixture.result()), [.finished])
    }

    func testParserIsReadyForTheNextReply() {
        XCTAssertEqual(
            parse(Fixture.reply("a") + Fixture.reply("b")),
            [.line("a"), .finished, .line("b"), .finished]
        )
    }

    func testErrorResultsAreClassified() {
        let cases: [(String, Int?, BrainError)] = [
            ("There's an issue with the selected model (opus). It may not exist or you may not have access to it.", nil,
             .modelUnavailable(.opus)),
            ("Opus is not available with this plan", nil, .modelUnavailable(.opus)),
            ("nope", 404, .modelUnavailable(.opus)),
            ("Not logged in \u{B7} Please run /login", nil, .notSignedIn),
            ("nope", 401, .notSignedIn),
            ("You've hit your limit", nil, .usageLimit),
            ("nope", 429, .usageLimit),
            ("overloaded", 529, .failed(status: 529)),
            ("something else", nil, .failed(status: nil)),
        ]
        for (text, status, expected) in cases {
            XCTAssertEqual(parse(Fixture.errorResult(text, status: status), tier: .opus), [.failed(expected)], text)
        }
        // The reason may come in the message before the result.
        let coded = Fixture.json(["type": "assistant", "error": "model_not_found", "message": ["content": [String]()]])
        XCTAssertEqual(parse(coded + Fixture.errorResult("no"), tier: .fable), [.failed(.modelUnavailable(.fable))])
    }

    func testUnclearResultCountsAsFailure() {
        XCTAssertEqual(parse(Fixture.json(["type": "result", "result": "a"])), [.failed(.failed(status: nil))])
        XCTAssertEqual(
            parse(Fixture.json(["type": "result", "is_error": false, "subtype": "error_max_turns"])),
            [.failed(.failed(status: nil))]
        )
    }

    func testErrorTextNeverShowsRawOutput() {
        let errors: [BrainError] = [
            .claudeNotFound, .launchFailed, .processExited, .brokenStream, .toolUse, .oversizeLine, .replyRestarted,
            .replyCutShort, .refused, .modelUnavailable(.opus), .notSignedIn, .usageLimit, .fableNotConfirmed,
            .failed(status: nil), .failed(status: 500),
        ]
        XCTAssertEqual(Set(errors.map(\.localizedDescription)).count, errors.count)
        XCTAssertEqual(BrainError.failed(status: 500).localizedDescription, "Claude reported an error (500).")
    }
}
