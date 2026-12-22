import Foundation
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
        XCTAssertEqual(parser.feed(Data(Fixture.blockStop.utf8)), [], "it may be cut off")
        XCTAssertEqual(parser.feed(Data(Fixture.stop("end_turn").utf8)), [.line("{\"cmd\":\"done\"}")])
        XCTAssertEqual(parser.feed(Data(Fixture.result("{\"cmd\":\"done\"}").utf8)), [.finished])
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
            + Fixture.setUp()
            + Fixture.json(["type": "system", "subtype": "status"])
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
            Fixture.setUp(tools: ["Bash"]),
            Fixture.setUp(servers: ["made-up"]),
            Fixture.json(["type": "stream_event", "parent_tool_use_id": 5, "event": ["type": "ping"]]),
            Fixture.json(["type": "stream_event", "parent_tool_use_id": "made-up-3", "event": ["type": "ping"]]),
        ]
        for text in cases {
            XCTAssertEqual(parse(Fixture.setUp() + text + Fixture.reply("a")), [.failed(.toolUse)], text)
        }
    }

    func testOversizeLinesFail() {
        var parser = StreamParser(tier: .haiku, maxReplyLine: 4)
        XCTAssertEqual(parser.feed(Data(Fixture.reply("ok\nabcde\nno").utf8)), [.line("ok"), .failed(.oversizeLine)])
        parser = StreamParser(tier: .haiku, maxStreamLine: 10)
        XCTAssertEqual(parser.feed(Data("{}\n{\"type\":\"long\"}".utf8)), [.failed(.oversizeLine)])
        parser = StreamParser(tier: .haiku, maxReplyLine: 4)
        XCTAssertEqual(parser.feed(Data((Fixture.setUp() + Fixture.result("abcde")).utf8)), [.failed(.oversizeLine)])
    }

    func testRestartAfterLinesWereHandedOnFails() {
        XCTAssertEqual(
            parse(Fixture.start + Fixture.delta("a\n") + Fixture.messageStart),
            [.line("a"), .failed(.replyRestarted)]
        )
    }

    func testRestartBeforeAnyLineStartsOver() {
        XCTAssertEqual(parse(Fixture.start + Fixture.delta("par") + Fixture.reply("a")), [.line("a"), .finished])
        XCTAssertEqual(
            parse(Fixture.start + Fixture.delta("par") + Fixture.messageStart + Fixture.result("a")),
            [.line("a"), .finished],
            "a retry that only sends a result"
        )
    }

    func testReplyThatEndsBadlyFails() {
        // The real order: the block ends before the reason is known.
        let cut = Fixture.start + Fixture.blockStart + Fixture.delta("a\nb") + Fixture.blockStop
        let reasons: [(String, BrainError)] = [
            ("max_tokens", .replyCutShort), ("something_new", .replyCutShort), ("refusal", .refused),
            ("model_context_window_exceeded", .contextFull),
        ]
        for (reason, error) in reasons {
            XCTAssertEqual(parse(cut + Fixture.stop(reason)), [.line("a"), .failed(error)], reason)
            XCTAssertEqual(parse(cut + Fixture.result("a\nb", stop: reason)), [.line("a"), .failed(error)], reason)
        }
        let silent = Fixture.json(["type": "result", "subtype": "success", "is_error": false, "result": "a\nb"])
        XCTAssertEqual(parse(cut + silent), [.line("a"), .failed(.replyCutShort)])
        XCTAssertEqual(parse(Fixture.setUp() + Fixture.event(["type": "error"])), [.failed(.failed(status: nil))])
        XCTAssertEqual(parse(Fixture.json(["type": "error"])), [.failed(.failed(status: nil))])
    }

    func testResultTextIsUsedOnlyWhenNothingWasStreamed() {
        XCTAssertEqual(parse(Fixture.setUp() + Fixture.result("a\nb")), [.line("a"), .line("b"), .finished])
    }

    func testResultThatDiffersFromTheStreamFails() {
        let begun = Fixture.start + Fixture.blockStart + Fixture.delta("a\nb") + Fixture.blockStop
        XCTAssertEqual(parse(begun + Fixture.result("a\nb\nc")), [.line("a"), .failed(.replyRestarted)])
        XCTAssertEqual(parse(begun + Fixture.result("")), [.line("a"), .failed(.replyRestarted)])
    }

    func testAnOldLimitNoticeDoesNotLabelALaterError() {
        let limit = Fixture.json(["type": "rate_limit_event", "rate_limit_info": ["status": "rejected"]])
        XCTAssertEqual(
            parse(limit + Fixture.reply("a") + Fixture.errorResult("no")),
            [.line("a"), .finished, .failed(.failed(status: nil))]
        )
    }

    func testTwoBlocksAreTwoLines() {
        let first = Fixture.start + Fixture.blockStart + Fixture.delta("a") + Fixture.blockStop
        let second = Fixture.blockStart + Fixture.delta("b") + Fixture.blockStop
        XCTAssertEqual(
            parse(first + second + Fixture.stop("end_turn") + Fixture.result("b")),
            [.line("a"), .line("b"), .finished]
        )
    }

    func testEmptyReplyFails() {
        XCTAssertEqual(parse(Fixture.setUp() + Fixture.result()), [.failed(.emptyReply)])
        XCTAssertEqual(parse(Fixture.reply(" \n")), [.failed(.emptyReply)])
    }

    func testNothingIsHandedOnBeforeASafeStart() {
        XCTAssertEqual(parse(Fixture.messageStart), [.failed(.unsafeStart)])
        XCTAssertEqual(parse(Fixture.result("a")), [.failed(.unsafeStart)])
        let bad: [[String: Any]] = [
            ["type": "system", "subtype": "init"],
            ["type": "system", "subtype": "init", "tools": [String]()],
            ["type": "system", "subtype": "init", "tools": "none", "mcp_servers": [String]()],
        ]
        for object in bad {
            XCTAssertEqual(parse(Fixture.json(object) + Fixture.reply("a")), [.failed(.unsafeStart)])
        }
        let missingKey = Fixture.json(["type": "system", "subtype": "init", "tools": [String](), "mcp_servers": [String]()])
        XCTAssertEqual(parse(missingKey + Fixture.reply("a")), [.failed(.unsafeStart)])
        let nullKey = Fixture.json([
            "type": "system", "subtype": "init", "tools": [String](), "mcp_servers": [String](), "apiKeySource": NSNull(),
        ])
        XCTAssertEqual(parse(nullKey + Fixture.reply("a")), [.failed(.unsafeStart)])
    }

    func testAPIKeyStopsTheReplyAndASignInDoesNot() {
        XCTAssertEqual(parse(Fixture.setUp(key: "ANTHROPIC_API_KEY") + Fixture.reply("a")), [.failed(.apiKeyInUse)])
        XCTAssertEqual(parse(Fixture.setUp(key: "oauth") + Fixture.reply("a")), [.line("a"), .finished])
    }

    func testUnreadableBlocksCannotHideAToolCall() {
        let contents: [Any] = [["odd", ["type": "tool_use"]] as [Any], [["name": "Bash"]], 5]
        for content in contents {
            let message = Fixture.json(["type": "assistant", "message": ["content": content]])
            XCTAssertEqual(parse(Fixture.start + message), [.failed(.brokenStream)])
        }
        XCTAssertEqual(parse(Fixture.start + Fixture.event(["type": "content_block_start"])), [.failed(.brokenStream)])
    }

    func testLongestAllowedTypeCommandFits() {
        // Escaped as a surrogate pair, each emoji takes twelve bytes.
        let text = String(repeating: "\\ud83d\\ude00", count: TaskLimits.maxTypedCharacters)
        let line = "{\"cmd\":\"type\",\"text\":\"\(text)\"}"
        XCTAssertEqual(parse(Fixture.reply(line)), [.line(line), .finished])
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
            ("nope", 404, .failed(status: 404)),
            ("This model is not available right now", 503, .failed(status: 503)),
            ("Not logged in \u{B7} Please run /login", nil, .notSignedIn),
            ("nope", 401, .notSignedIn),
            ("You've hit your limit", nil, .usageLimit(resetsAt: nil)),
            ("nope", 429, .rateLimited),
            ("Your credit balance is too low", nil, .billingProblem),
            ("Prompt is too long", nil, .contextFull),
            ("nope", 529, .overloaded),
            ("Connection error.", nil, .offline),
            ("something else", nil, .failed(status: nil)),
        ]
        for (text, status, expected) in cases {
            XCTAssertEqual(parse(Fixture.errorResult(text, status: status), tier: .opus), [.failed(expected)], text)
        }
        // The reason may come in the message before the result.
        let coded = Fixture.json(["type": "assistant", "error": "model_not_found", "message": ["content": [String]()]])
        XCTAssertEqual(parse(coded + Fixture.errorResult("no"), tier: .fable), [.failed(.modelUnavailable(.fable))])
        let limit = Fixture.json(["type": "rate_limit_event", "rate_limit_info": ["status": "rejected", "resetsAt": 1000] as [String: Any]])
        let reset = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(parse(limit + Fixture.errorResult("no")), [.failed(.usageLimit(resetsAt: reset))])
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
            .claudeNotFound, .badClaudePath(.notAbsolute), .badClaudePath(.missing), .badClaudePath(.isFolder),
            .badClaudePath(.notExecutable), .folderUnavailable, .launchFailed, .endedAtOnce(code: 2), .processExited(code: nil),
            .processExited(code: 2), .timedOut, .brokenStream, .unsafeStart, .apiKeyInUse, .toolUse, .oversizeLine,
            .replyRestarted, .replyCutShort, .emptyReply, .refused, .contextFull, .missingSummary, .badImage,
            .modelUnavailable(.opus), .notSignedIn, .usageLimit(resetsAt: nil), .usageLimit(resetsAt: Date()),
            .endedAtOnce(code: 126), .endedAtOnce(code: 127), .overloaded, .offline, .rateLimited, .billingProblem, .fableNotConfirmed, .failed(status: nil), .failed(status: 500),
        ]
        XCTAssertEqual(Set(errors.map(\.localizedDescription)).count, errors.count)
        for text in ["marker-1", "opus may not exist marker-1", "usage limit marker-1", "run /login marker-1"] {
            guard case .failed(let error)? = parse(Fixture.errorResult(text), tier: .opus).last else {
                XCTFail("no error for \(text)")
                continue
            }
            XCTAssertFalse("\(error) \(error.localizedDescription)".contains("marker"), text)
        }
        XCTAssertEqual(BrainError.failed(status: 500).localizedDescription, "Claude reported an error (500).")
    }
}
