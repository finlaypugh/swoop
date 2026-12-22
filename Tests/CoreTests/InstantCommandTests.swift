import XCTest
import SwoopShared
@testable import SwoopCore

final class InstantCommandTests: XCTestCase {
    func testSimpleRequests() {
        let expected: [(String, Action)] = [
            ("scroll down", .scroll(direction: .down, amount: 3, target: nil)),
            ("Please scroll UP a lot.", .scroll(direction: .up, amount: 10, target: nil)),
            ("scroll left a bit", .scroll(direction: .left, amount: 1, target: nil)),
            ("scroll right please", .scroll(direction: .right, amount: 3, target: nil)),
            ("page down", .key(KeyStroke(key: "pagedown"))),
            ("Page up!", .key(KeyStroke(key: "pageup"))),
            ("open Safari", .openApp(name: "Safari")),
            ("Launch Visual Studio Code", .openApp(name: "Visual Studio Code")),
            ("quit Music", .quitApp(name: "Music")),
            ("copy", .key(KeyStroke(key: "c", modifiers: [.command]))),
            ("paste it", .key(KeyStroke(key: "v", modifiers: [.command]))),
            ("undo", .key(KeyStroke(key: "z", modifiers: [.command]))),
            ("redo", .key(KeyStroke(key: "z", modifiers: [.command, .shift]))),
            ("press enter", .key(KeyStroke(key: "return"))),
            ("press the escape key", .key(KeyStroke(key: "escape"))),
            ("hit tab", .key(KeyStroke(key: "tab"))),
            ("type \"Hello, and then World\"", .type(text: "Hello, and then World")),
            ("Type \u{201C}Hi there\u{201D}", .type(text: "Hi there")),
        ]
        for (request, action) in expected { XCTAssertEqual(InstantCommands.action(for: request), action, request) }
    }

    func testAnythingElseGoesToTheModel() {
        let requests = [
            "", "   ", "please", "scroll", "scroll down and click send", "scroll down then up", "scroll down, click send",
            "scroll sideways", "scroll down to the end", "open", "open the settings menu", "open my last email",
            "open Mail and send it", "open new tab", "open example.com", "open /tmp/x", "open one two three four",
            "quit", "quit everything", "quit Mail & Safari", "copy the first line", "press cmd+q", "press send",
            "press enter twice", "type hello", "type \"\"", "type \"a\" and press \"b\"", "type \"a\" then stop",
            "what is on my screen?", "scroll down\nclick send", "copy \u{1B}", String(repeating: "scroll down ", count: 40),
            #"{"cmd":"click","id":1}"#,
        ]
        for request in requests { XCTAssertNil(InstantCommands.action(for: request), request) }
    }

    func testInstantCommandsGetTheSameChecks() throws {
        let enter = try XCTUnwrap(InstantCommands.action(for: "press enter"))
        assertRefused(enter, Fixtures.screen(Fixtures.terminal), .terminal)
        let quit = try XCTUnwrap(InstantCommands.action(for: "quit Music"))
        assertAsks(quit, Fixtures.writing, .quitting)
        let password = Fixtures.element(1, "AXTextField", "Key", secure: true)
        let typed = try XCTUnwrap(InstantCommands.action(for: "type \"hello\""))
        assertRefused(typed, Fixtures.screen(Fixtures.browser, [password], focus: password), .passwordField)
    }
}
