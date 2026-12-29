import SwoopActing
import SwoopShared
import XCTest
@testable import Swoop
@testable import SwoopInterface

@MainActor
private final class MadeUpWindows: InterfaceWindows {
    var isCommandBarVisible = false
    var confirmation: ConfirmationRequest?
    var announced: [String] = []

    func showCommandBar(takingKeyboard: Bool) { isCommandBarVisible = true }
    func hideCommandBar() { isCommandBarVisible = false }
    func releaseKeyboard() {}
    func showConfirmation(_ request: ConfirmationRequest) { confirmation = request }
    func hideConfirmation() { confirmation = nil }
    func showMarker(at point: ScreenPoint, label: String) {}
    func hideMarker() {}
    func displaysChanged() {}
    func announce(_ text: String) { announced.append(text) }
}

@MainActor
private final class MadeUpSpeech: SpeechRecognizing {
    let isOnDeviceSupported = true
    var isOn = false
    var text = ""
    var isFinal = true
    private var event: (@MainActor @Sendable (SpeechEvent) -> Void)?

    func requestPermission() async -> VoicePermission { .granted }
    func start(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws { XCTFail("not a long recording") }
    func startLong(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws {
        isOn = true
        text = ""
        event = onEvent
    }
    func finish(hurryIf: @escaping @MainActor @Sendable (String) -> Bool) async -> SpokenText {
        isOn = false
        return SpokenText(text: text, isFinal: isFinal)
    }
    func cancel() { isOn = false }

    /// Says a phrase, and Speech marks its end.
    func say(_ words: String, _ clock: FakeClock) {
        text += (text.isEmpty ? "" : " ") + words
        event?(.long(.words(text, .partial)))
        clock.advance(.milliseconds(2100))
        event?(.long(.words(text, .phraseEnd)))
        clock.advance(.milliseconds(800))
    }
}

@MainActor
private final class MadeUpSpeaker: SpeechSpeaking {
    func speak(_ text: String) {}
    func stopSpeaking() {}
}

@MainActor
private final class MadeUpKey: HotKeyRegistering {
    var press: () -> Void = {}
    var release: () -> Void = {}

    func register(_ key: HoldKey, onPress: @escaping () -> Void, onRelease: @escaping () -> Void) -> Bool {
        press = onPress
        release = onRelease
        return true
    }
    func unregister() {}
}

/// The real interface and the real task loop together, with a made-up Mac around them.
@MainActor
final class KeepTalkingWiringTests: XCTestCase {
    private let click = #"{"cmd":"click","id":1}"#
    private let done = #"{"cmd":"done"}"#

    @MainActor
    private struct Setup {
        let clock = FakeClock()
        let windows = MadeUpWindows()
        let speech = MadeUpSpeech()
        let key = MadeUpKey()
        let ui: InterfaceController
        let harness: Harness

        init(_ replies: [[String]?], labels: [String] = ["Play"]) {
            let clock = self.clock
            let endingSilence = TaskCoordinator.endingSilence
            ui = InterfaceController(
                model: AssistantViewModel(), windows: windows, speech: speech, speaker: MadeUpSpeaker(), hotKey: key)
            harness = Harness(
                replies, labels: labels,
                waitForPause: { time in
                    if time == endingSilence { try await Task.sleep(for: .seconds(600)) }
                    if Task.isCancelled { throw CancellationError() }
                    clock.advance(time)
                },
                installed: ["Mail", "Notes"], now: { clock.now }, presenter: ui)
            harness.coordinator.connect(to: ui)
            ui.registerHoldKey()
            ui.perform(.keepTalking(true))
        }

        func click() async {
            ui.model.toggleMicrophone()
            await ui.voiceWork?.value
        }
    }

    func testAWholeRecordingWithTheButton() async {
        let setup = Setup([[click, done], [#"{"cmd":"done","text":"Found it."}"#]], labels: ["Send"])
        let model = setup.ui.model
        await setup.click()
        setup.speech.say("open Mail", setup.clock)
        await setup.harness.until { setup.harness.hands.performed == [.openApp(name: "Mail")] }
        XCTAssertTrue(setup.speech.isOn)
        XCTAssertTrue(model.isListening)

        // It wants to press Send: that is asked, but not into the open microphone.
        setup.speech.say("find the button", setup.clock)
        await setup.harness.until { model.commands?.rows.last?.state.label.hasPrefix("Will ask") == true }
        setup.speech.say("yes", setup.clock)
        XCTAssertNil(setup.windows.confirmation)
        XCTAssertTrue(model.isListening)
        XCTAssertTrue(model.canStop)
        XCTAssertFalse(model.canSubmit)

        await setup.click()
        await setup.harness.until { setup.windows.confirmation != nil }
        XCTAssertFalse(setup.speech.isOn)
        XCTAssertEqual(setup.harness.hands.performed.count, 1)
        // The microphone cannot come on now.
        await setup.click()
        XCTAssertFalse(setup.speech.isOn)
        guard let question = setup.windows.confirmation else { return }
        model.answer(question, approved: true)
        await setup.harness.until { setup.harness.coordinator.batch == nil }
        XCTAssertEqual(setup.harness.hands.performed.count, 2)
        XCTAssertFalse(model.canStop)
        XCTAssertTrue(model.canSubmit)
    }

    func testAWholeRecordingWithTheKey() async {
        let setup = Setup([[click, done]])
        setup.key.press()
        await setup.ui.voiceWork?.value
        setup.speech.say("find the button", setup.clock)
        await setup.harness.until { setup.harness.model.requests.count == 1 }
        await setup.harness.until { setup.ui.model.commands?.rows.last?.state == .doing("When you let go") }
        XCTAssertEqual(setup.harness.hands.performed, [])
        setup.key.release()
        await setup.ui.voiceWork?.value
        await setup.harness.until { setup.harness.coordinator.batch == nil }
        XCTAssertEqual(setup.harness.hands.performed.count, 1)
        XCTAssertEqual(setup.ui.model.status, .finished("Done."))
        XCTAssertNil(setup.ui.model.commands)
    }

    func testDoubleEscapeStopEscapeAndClose() async {
        for (way, source) in [("double escape", "key"), ("double escape", "button"), ("stop", "button"), ("escape", "key"),
                              ("spoken", "button"), ("close", "button")] {
            let setup = Setup([nil])
            if source == "key" { setup.key.press() } else { setup.ui.model.toggleMicrophone() }
            await setup.ui.voiceWork?.value
            setup.speech.say("find the report", setup.clock)
            await setup.harness.until { setup.harness.model.requests.count == 1 }
            setup.speech.say("delete the draft", setup.clock)
            switch way {
            case "double escape": setup.harness.monitor.send(.stop)
            case "stop": setup.ui.model.stop()
            case "escape": setup.ui.model.escape()
            case "spoken": setup.speech.say("stop", setup.clock)
            default: setup.ui.model.close()
            }
            if way == "spoken" {
                XCTAssertTrue(setup.speech.isOn)
                XCTAssertFalse(setup.harness.coordinator.isRunning)
                await setup.click()
            }
            if way == "close" {
                XCTAssertFalse(setup.speech.isOn)
                // What was begun goes on; what waited for the end of talking does not.
                XCTAssertTrue(setup.harness.coordinator.isRunning)
                setup.harness.model.finishOpenReply([done])
            }
            await setup.harness.until { setup.harness.coordinator.batch == nil }
            XCTAssertFalse(setup.speech.isOn, way)
            XCTAssertFalse(setup.harness.coordinator.isRunning, way)
            XCTAssertEqual(setup.harness.model.requests.count, 1, way)
            XCTAssertEqual(setup.harness.hands.performed, [], way)
            XCTAssertFalse(setup.ui.model.canStop, way)
        }
    }

    func testTalkingAgainOverWhatIsUnderWay() async {
        let setup = Setup([nil, [done]])
        await setup.click()
        setup.speech.say("find the report", setup.clock)
        await setup.click()
        await setup.harness.until { setup.harness.model.requests.count == 1 }
        await setup.click()
        XCTAssertEqual(setup.ui.model.status, .paused(TaskCoordinator.talkingText))
        setup.speech.say("open Mail", setup.clock)
        await setup.click()
        setup.harness.model.finishOpenReply([done])
        await setup.harness.until { setup.harness.coordinator.batch == nil }
        XCTAssertEqual(setup.harness.hands.performed, [.openApp(name: "Mail")])
        XCTAssertEqual(setup.ui.model.status, .finished("Done: 2 commands."))
        XCTAssertEqual(setup.ui.model.commands?.isOpen, false)
    }

    func testWordsThatAreNotSureEndInTheTextField() async {
        let setup = Setup([])
        await setup.click()
        setup.speech.say("delete the draft", setup.clock)
        setup.speech.isFinal = false
        await setup.click()
        XCTAssertEqual(setup.ui.model.draft, "delete the draft")
        XCTAssertEqual(setup.ui.model.notice?.hasPrefix(VoiceSession.longUnfinishedNotice), true)
        XCTAssertEqual(setup.harness.model.requests.count, 0)
        XCTAssertTrue(setup.ui.model.canSubmit)
    }
}
