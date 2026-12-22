import XCTest
import SwoopShared
@testable import SwoopCore

final class CommandReaderTests: XCTestCase {
    private let good: [(String, ModelCommand)] = [
        (#"{"cmd":"click","id":12}"#, .action(.click(target: .element(id: 12), button: .left, count: 1), riskHint: nil)),
        (#"{"cmd":"click","x":640,"y":210.5,"label":"Play"}"#,
         .action(.click(target: .imagePoint(x: 640, y: 210.5, label: "Play"), button: .left, count: 1), riskHint: nil)),
        (#"{"cmd":"click","x":1,"y":2,"label":"Send","risk":"send"}"#,
         .action(.click(target: .imagePoint(x: 1, y: 2, label: "Send"), button: .left, count: 1), riskHint: .send)),
        (#"{"cmd":"double_click","id":3}"#, .action(.click(target: .element(id: 3), button: .left, count: 2), riskHint: nil)),
        (#"{"cmd":"right_click","id":3}"#, .action(.click(target: .element(id: 3), button: .right, count: 1), riskHint: nil)),
        (#"{"cmd":"type","text":"hello"}"#, .action(.type(text: "hello"), riskHint: nil)),
        (#"{"cmd":"type","text":"a\"b\\c\/d\n\u0041\ud83d\ude00"}"#, .action(.type(text: "a\"b\\c/d\nA\u{1F600}"), riskHint: nil)),
        (#"{"cmd":"key","keys":"cmd+s"}"#, .action(.key(KeyStroke(key: "s", modifiers: [.command])), riskHint: nil)),
        (#"{"cmd":"key","keys":"Enter","risk":"send"}"#, .action(.key(KeyStroke(key: "return")), riskHint: .send)),
        (#"{"cmd":"scroll","direction":"down","amount":3}"#, .action(.scroll(direction: .down, amount: 3, target: nil), riskHint: nil)),
        (#"{"cmd":"scroll","direction":"up"}"#, .action(.scroll(direction: .up, amount: 3, target: nil), riskHint: nil)),
        (#"{"cmd":"scroll","direction":"down","amount":3,"id":12}"#,
         .action(.scroll(direction: .down, amount: 3, target: .element(id: 12)), riskHint: nil)),
        (#"{"cmd":"scroll","direction":"down","x":5,"y":6,"label":"List"}"#,
         .action(.scroll(direction: .down, amount: 3, target: .imagePoint(x: 5, y: 6, label: "List")), riskHint: nil)),
        (#"{"cmd":"open","app":"Safari"}"#, .action(.openApp(name: "Safari"), riskHint: nil)),
        (#"{"cmd":"quit","app":"Safari"}"#, .action(.quitApp(name: "Safari"), riskHint: nil)),
        (#"{"cmd":"wait","seconds":1.5e0}"#, .action(.wait(seconds: 1.5), riskHint: nil)),
        (#"  { "cmd" : "look" } "#, .look),
        (#"{"cmd":"say","text":"Two windows are open."}"#, .say("Two windows are open.")),
        (#"{"cmd":"done"}"#, .done(nil)),
        (#"{"cmd":"done","text":"Opened it"}"#, .done("Opened it")),
        (#"{"cmd":"escalate","reason":"too many steps"}"#, .escalate(reason: "too many steps")),
    ]

    func testReadsEveryCommand() {
        for (line, command) in good { XCTAssertEqual(CommandReader.read(line), command, line) }
    }

    func testRule_brokenReply_harmlessActionPasses() {
        var reader = ReplyReader()
        XCTAssertEqual(reader.read(#"{"cmd":"scroll","direction":"down","amount":2}"#),
                       .command(.action(.scroll(direction: .down, amount: 2, target: nil), riskHint: nil)))
        XCTAssertEqual(reader.read("  \r"), .blank)
        XCTAssertEqual(reader.read(#"{"cmd":"say","text":"ok"}"#), .command(.say("ok")))
        XCTAssertFalse(reader.isBroken)
    }

    func testRule_brokenReply_isBlockedOrAsks() {
        let long = String(repeating: "a", count: 70_000)
        let bad: [String] = [
            "", "hello", "null", "[]", "{}", "42", "\"look\"", "```json", "```",
            #"Sure! {"cmd":"look"}"#, #"{"cmd":"look"} done"#, #"{"cmd":"look"}{"cmd":"look"}"#, #"[{"cmd":"look"}]"#,
            #"{"cmd":"look""#, #"{"cmd":"look",}"#, #"{cmd:"look"}"#, #"{'cmd':'look'}"#, #"{"cmd" "look"}"#,
            #"{"cmd":"LOOK"}"#, #"{"cmd":"shell","text":"x"}"#, #"{"cmd":3}"#, #"{"cmd":null}"#, #"{"cmd":{"a":1}}"#,
            #"{"text":"no command"}"#, #"{"cmd":"look","extra":1}"#, #"{"cmd":"look","risk":"send"}"#,
            #"{"cmd":"look","cmd":"done"}"#, #"{"cmd":"click","id":1,"id":2}"#,
            #"{"cmd":"click"}"#, #"{"cmd":"click","id":"1"}"#, #"{"cmd":"click","id":1.5}"#, #"{"cmd":"click","id":1.0}"#,
            #"{"cmd":"click","id":-1}"#, #"{"cmd":"click","id":01}"#, #"{"cmd":"click","id":true}"#,
            #"{"cmd":"click","id":99999999999999999999999}"#, #"{"cmd":"click","id":1e400}"#, #"{"cmd":"click","id":1e2}"#,
            #"{"cmd":"click","id":1,"x":1,"y":1,"label":"a"}"#, #"{"cmd":"click","id":1,"risk":"maybe"}"#,
            #"{"cmd":"click","id":1,"risk":1}"#,
            #"{"cmd":"click","x":1,"y":1}"#, #"{"cmd":"click","x":1,"label":"a"}"#, #"{"cmd":"click","x":1,"y":1,"label":" "}"#,
            #"{"cmd":"click","x":-1,"y":1,"label":"a"}"#, #"{"cmd":"click","x":1,"y":1e9,"label":"a"}"#,
            #"{"cmd":"click","x":1.,"y":1,"label":"a"}"#, #"{"cmd":"click","x":.5,"y":1,"label":"a"}"#,
            #"{"cmd":"click","x":1e,"y":1,"label":"a"}"#, #"{"cmd":"click","x":"1","y":1,"label":"a"}"#,
            #"{"cmd":"type"}"#, #"{"cmd":"type","text":""}"#, #"{"cmd":"type","text":5}"#,
            #"{"cmd":"type","text":"\u0003"}"#, #"{"cmd":"type","text":"\u001b"}"#, #"{"cmd":"type","text":"\b"}"#,
            #"{"cmd":"type","text":"\uf700"}"#, #"{"cmd":"type","text":"\u202edneS"}"#, #"{"cmd":"type","text":"\f"}"#,
            #"{"cmd":"type","text":"\ud83d"}"#, #"{"cmd":"type","text":"\ud83dabcdef"}"#, #"{"cmd":"type","text":"\ude00"}"#,
            #"{"cmd":"type","text":"\u12"}"#, #"{"cmd":"type","text":"\uzzzz"}"#, #"{"cmd":"type","text":"\q"}"#,
            #"{"cmd":"type","text":"\"#, #"{"cmd":"type","text":"open"#, "{\"cmd\":\"type\",\"text\":\"a\u{1}b\"}",
            "{\"cmd\":\"type\",\"text\":\"\(long)\"}", "{\"cmd\":\"type\",\"text\":\"\(long.prefix(6_000))\"}",
            #"{"cmd":"key"}"#, #"{"cmd":"key","keys":""}"#, #"{"cmd":"key","keys":"cmd"}"#, #"{"cmd":"key","keys":"cmd+"}"#,
            #"{"cmd":"key","keys":"cmd + s"}"#, #"{"cmd":"key","keys":"cmd+cmd+s"}"#, #"{"cmd":"key","keys":"hyper+s"}"#,
            #"{"cmd":"key","keys":"cmd+st"}"#, #"{"cmd":"key","keys":"s+cmd"}"#, #"{"cmd":"key","keys":"f5"}"#,
            #"{"cmd":"key","keys":"\u0455"}"#,
            #"{"cmd":"scroll"}"#, #"{"cmd":"scroll","direction":"sideways"}"#, #"{"cmd":"scroll","direction":"down","amount":0}"#,
            #"{"cmd":"scroll","direction":"down","amount":999}"#, #"{"cmd":"scroll","direction":"down","amount":"3"}"#,
            #"{"cmd":"scroll","direction":"down","x":5,"y":6}"#, #"{"cmd":"scroll","direction":"down","label":"List"}"#,
            #"{"cmd":"scroll","direction":"down","id":"1"}"#, #"{"cmd":"click","x":1,"y":1,"label":"\u200b"}"#,
            #"{"cmd":"open"}"#, #"{"cmd":"open","app":""}"#, #"{"cmd":"open","app":" Safari"}"#, #"{"cmd":"open","app":"Saf\u0000ari"}"#,
            #"{"cmd":"open","app":"Saf\nari"}"#, #"{"cmd":"open","app":"Saf\u200bari"}"#, #"{"cmd":"open","app":"/tmp/x.command"}"#,
            #"{"cmd":"open","app":"..\\x"}"#, #"{"cmd":"open","app":"-a"}"#, #"{"cmd":"open","app":"~x"}"#,
            #"{"cmd":"open","app":"file:x"}"#, #"{"cmd":"open","app":"!!"}"#, "{\"cmd\":\"open\",\"app\":\"\(long.prefix(101))\"}",
            #"{"cmd":"quit"}"#, #"{"cmd":"quit","app":"a/b"}"#,
            #"{"cmd":"wait"}"#, #"{"cmd":"wait","seconds":-1}"#, #"{"cmd":"wait","seconds":3600}"#, #"{"cmd":"wait","seconds":"1"}"#,
            #"{"cmd":"say"}"#, #"{"cmd":"say","text":""}"#, #"{"cmd":"say","text":" \n"}"#, #"{"cmd":"done","text":"\u200b"}"#, #"{"cmd":"escalate","reason":" "}"#, #"{"cmd":"done","text":4}"#, #"{"cmd":"escalate"}"#,
        ]
        for line in bad {
            XCTAssertNil(CommandReader.read(line), String(line.prefix(80)))
            guard !line.isEmpty else { continue }
            var reader = ReplyReader()
            XCTAssertEqual(reader.read(line), .broken, String(line.prefix(80)))
            XCTAssertEqual(reader.read(#"{"cmd":"click","id":1}"#), .broken, "nothing runs after a bad line")
            XCTAssertTrue(reader.isBroken)
        }
    }

    func testTheLongestTextFitsInALine() {
        let text = String(repeating: "\u{1F600}", count: TaskLimits.maxTypedCharacters)
        let escaped = String(repeating: "\\ud83d\\ude00", count: TaskLimits.maxTypedCharacters)
        XCTAssertEqual(CommandReader.read("{\"cmd\":\"type\",\"text\":\"\(escaped)\"}"), .action(.type(text: text), riskHint: nil))
    }

    func testCapitalsHoldShift() {
        XCTAssertEqual(KeyNames.parse("A"), KeyStroke(key: "a", modifiers: [.shift]))
        XCTAssertEqual(KeyNames.parse("cmd+S"), KeyStroke(key: "s", modifiers: [.command]))
    }

    func testCutShortLinesNeverRun() {
        for (line, _) in good {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            for length in 0..<trimmed.count {
                XCTAssertNil(CommandReader.read(String(trimmed.prefix(length))), "\(trimmed) cut to \(length)")
            }
        }
    }

    func testNothingRunsAfterTheReplyEnds() {
        for end in [#"{"cmd":"done"}"#, #"{"cmd":"look"}"#, #"{"cmd":"escalate","reason":"hard"}"#] {
            var reader = ReplyReader()
            guard case .command = reader.read(end) else { return XCTFail(end) }
            XCTAssertTrue(reader.hasEnded)
            XCTAssertEqual(reader.read(#"{"cmd":"click","id":1}"#), .afterEnd)
        }
    }

    func testKeyNames() {
        XCTAssertEqual(KeyNames.parse("cmd++"), KeyStroke(key: "+", modifiers: [.command]))
        XCTAssertEqual(KeyNames.parse("+"), KeyStroke(key: "+"))
        XCTAssertEqual(KeyNames.parse("Ctrl+Alt+Shift+Backspace"), KeyStroke(key: "delete", modifiers: [.control, .option, .shift]))
        XCTAssertEqual(KeyStroke(key: "\r").canonicalKey, "return")
        XCTAssertEqual(KeyStroke(key: "ESC").canonicalKey, "escape")
        XCTAssertEqual(KeyStroke(key: "\u{FF31}").canonicalKey, "q")
        XCTAssertNil(KeyStroke(key: "\u{200B}").canonicalKey)
        XCTAssertNil(KeyStroke(key: "return ").canonicalKey)
    }
}
