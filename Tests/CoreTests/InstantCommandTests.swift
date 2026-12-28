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

    func testOtherWaysToBringSomethingUp() {
        let expected: [(String, Action)] = [
            ("switch to Mail", .openApp(name: "Mail")),
            ("Switch over to Google Chrome.", .openApp(name: "Google Chrome")),
            ("bring up Notes", .openApp(name: "Notes")),
            ("please go to Claude", .openApp(name: "Claude")),
            ("go to YouTube", .openSite(.youtube)),
            ("bring up Google Calendar", .openSite(.googleCalendar)),
            ("scroll down a little bit", .scroll(direction: .down, amount: 1, target: nil)),
            ("new tab", .key(KeyStroke(key: "t", modifiers: [.command]))),
            ("Open a new tab.", .key(KeyStroke(key: "t", modifiers: [.command]))),
            ("go back", .key(KeyStroke(key: "[", modifiers: [.command]))),
            ("go back a page please", .key(KeyStroke(key: "[", modifiers: [.command]))),
            ("go forward", .key(KeyStroke(key: "]", modifiers: [.command]))),
        ]
        for (request, action) in expected { XCTAssertEqual(InstantCommands.action(for: request), action, request) }
    }

    func testUnclearPlacesGoToTheModel() {
        let requests = [
            "go to the second email", "go to settings", "go to my inbox", "go to Downloads", "go to the bottom",
            "go to page 3", "go to example.com", "go to sleep", "go back to Mail", "go back twice", "go to",
            "switch to", "switch to YouTube", "switch to Opus", "switch to auto", "switch to dark mode",
            "switch to the other one", "switch tabs", "bring up volume", "bring it up", "new tab in Safari",
        ]
        for request in requests { XCTAssertNil(InstantCommands.action(for: request), request) }
    }

    func testNewKeyCommandsGetTheSameChecks() throws {
        for request in ["new tab", "go back"] {
            let action = try XCTUnwrap(InstantCommands.action(for: request))
            assertRefused(action, Fixtures.screen(Fixtures.terminal), .terminal)
        }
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
