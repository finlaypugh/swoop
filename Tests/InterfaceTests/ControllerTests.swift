import AppKit
import SwoopShared
import XCTest
@testable import SwoopInterface

/// The order of events, practice mode, notices and shutting down.
@MainActor
final class ControllerTests: XCTestCase {
    private func submit(_ text: String, to rig: Rig) {
        rig.model.draft = text
        rig.model.submit()
    }

    // MARK: Confirmation

    func testCardIsGoneAndKeyboardReleasedBeforeConfirm() {
        let rig = Rig()
        let request = exampleRequest()
        rig.ui.show(status: .awaitingConfirmation(request))
        rig.windows.calls = []
        var cardWasUp = true
        var callsBefore: [String] = []
        rig.delegate.onConfirm = {
            cardWasUp = rig.windows.confirmation != nil || rig.ui.isShowingConfirmation
            callsBefore = rig.windows.calls
        }
        rig.model.answer(request, approved: true)
        XCTAssertFalse(cardWasUp)
        XCTAssertEqual(callsBefore, ["release"])
        XCTAssertFalse(rig.model.allowsKeyboard)
        XCTAssertEqual(rig.delegate.confirmations.map(\.0), [request.id])
        XCTAssertEqual(rig.delegate.confirmations.map(\.1), [true])
    }

    func testTheAppHearsAboutACardBeforeItShows() {
        let rig = Rig()
        var log: [String] = []
        rig.ui.onConfirmationShowingChanged = { log.append("app \($0)") }
        rig.windows.onCardChange = { log.append(rig.windows.confirmation == nil ? "hidden" : "shown") }
        let request = exampleRequest()
        rig.ui.show(status: .awaitingConfirmation(request))
        rig.model.answer(request, approved: false)
        XCTAssertEqual(log, ["app true", "shown", "hidden", "app false"])
    }

    func testADifferentQuestionWithAnAnsweredIDIsShown() {
        let rig = Rig()
        let request = exampleRequest()
        rig.ui.show(status: .awaitingConfirmation(request))
        rig.model.answer(request, approved: true)
        let other = ConfirmationRequest(id: request.id, title: "Another?", detail: "Example.", confirmLabel: "Delete")
        rig.ui.show(status: .awaitingConfirmation(other))
        XCTAssertEqual(rig.windows.confirmation, other)
        XCTAssertEqual(rig.delegate.calls, ["confirm true"])
    }

    func testAnAnswerToOtherWordingUnderTheSameIDIsIgnored() {
        let rig = Rig()
        let first = exampleRequest()
        let second = ConfirmationRequest(id: first.id, title: "Another?", detail: "Example.", confirmLabel: "Delete")
        rig.ui.show(status: .awaitingConfirmation(first))
        rig.ui.show(status: .awaitingConfirmation(second))
        rig.model.answer(first, approved: true)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.windows.confirmation, second)
        rig.model.answer(second, approved: true)
        XCTAssertEqual(rig.delegate.calls, ["confirm true"])
    }

    // MARK: Keyboard and commands during a task

    func testOpeningTheBarDoesNotTakeTheKeyboardDuringATask() {
        for status in [AssistantStatus.thinking, .acting("Typing"), .awaitingConfirmation(exampleRequest())] {
            let rig = Rig()
            rig.ui.show(status: status)
            rig.ui.perform(.openCommandBar)
            XCTAssertEqual(rig.windows.calls.last, "bar")
        }
    }

    func testNoNewCommandWhilePaused() async {
        let rig = Rig()
        rig.ui.show(status: .paused("you moved the mouse"))
        submit("another", to: rig)
        XCTAssertEqual(rig.model.draft, "another")
        await rig.hold()
        XCTAssertEqual(rig.speech.starts, 0)
        XCTAssertEqual(rig.model.notice, AssistantViewModel.pausedNotice)
        XCTAssertTrue(rig.windows.announced.contains(AssistantViewModel.pausedNotice))
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testSpeechDuringATaskIsKeptButNotSent() {
        let rig = Rig()
        rig.ui.show(status: .acting("Clicking"))
        XCTAssertFalse(rig.model.submitSpoken("another"))
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "another")
        XCTAssertEqual(rig.model.notice, AssistantViewModel.runningNotice)
    }

    // MARK: Practice mode

    func testPracticeModeTurnsOnAtOnceDuringATask() {
        let rig = Rig()
        rig.ui.show(status: .acting("Clicking"))
        rig.model.setPracticeMode(true)
        XCTAssertEqual(rig.delegate.calls, ["practice true"])
        XCTAssertEqual(rig.model.practiceNote?.contains("may still finish"), true)
        rig.ui.show(status: .thinking)
        XCTAssertEqual(rig.model.practiceNote, "Practice mode is on. Nothing will be sent to your Mac.")
    }

    func testPracticeModeTurnsOffOnlyFromTheNextTask() {
        let waiting: [AssistantStatus] = [
            .thinking, .acting("Clicking"), .paused(""), .awaitingConfirmation(exampleRequest()),
        ]
        for status in waiting {
            let rig = Rig()
            rig.ui.restore(modelChoice: .auto, practiceMode: true, speaksReplies: false)
            rig.ui.show(status: status)
            rig.model.setPracticeMode(false)
            XCTAssertEqual(rig.delegate.calls, [])
            XCTAssertTrue(rig.model.isPracticeMode)
            XCTAssertFalse(rig.model.isPracticeSwitchOn)
            rig.ui.show(status: .finished(""))
            XCTAssertEqual(rig.delegate.calls, [])
            submit("next", to: rig)
            XCTAssertEqual(rig.delegate.calls, ["practice false", "submit next"])
            XCTAssertFalse(rig.model.isPracticeMode)
        }
    }

    func testPracticeModeStaysOnBetweenACommandAndItsFirstStatus() {
        let rig = Rig()
        rig.model.setPracticeMode(true)
        submit("first", to: rig)
        rig.model.setPracticeMode(false)
        XCTAssertEqual(rig.delegate.calls, ["practice true", "submit first"])
        XCTAssertTrue(rig.model.isPracticeMode)
        // Changing one's mind keeps it on.
        rig.model.setPracticeMode(true)
        rig.ui.show(status: .finished(""))
        submit("second", to: rig)
        XCTAssertEqual(rig.delegate.calls, ["practice true", "submit first", "submit second"])
        XCTAssertTrue(rig.model.isPracticeMode)
    }

    // MARK: Notices and saved choices

    func testATakenTalkKeyIsAnnouncedAndStaysUntilResolved() {
        let rig = Rig()
        rig.hotKey.succeeds = false
        rig.ui.registerHoldKey()
        XCTAssertTrue(rig.windows.isCommandBarVisible)
        XCTAssertEqual(rig.windows.announced.count, 1)
        rig.ui.show(status: .thinking)
        rig.ui.show(status: .idle)
        XCTAssertNotNil(rig.model.notice)
        rig.ui.openCommandBar()
        XCTAssertEqual(rig.windows.announced.count, 1)
        rig.hotKey.succeeds = true
        rig.ui.openCommandBar()
        XCTAssertNil(rig.model.notice)
    }

    func testTheChosenModelIsAlwaysListedAndAResetIsSaid() {
        let rig = Rig()
        rig.ui.restore(modelChoice: .fixed(.opus), practiceMode: false, speaksReplies: false)
        XCTAssertEqual(rig.model.modelOptions.map(\.title), ["Auto", "Opus"])
        XCTAssertEqual(
            ModelPicker.options(available: [.haiku], choice: .fixed(.opus)).map(\.title),
            ["Auto", "Haiku", "Opus (not available)"]
        )
        rig.ui.showAvailableModels([.haiku])
        XCTAssertEqual(rig.model.modelChoice, .auto)
        XCTAssertEqual(rig.model.notice?.contains("Opus"), true)
    }

    func testPinnedIsShownOnlyForThePinnedModel() {
        XCTAssertEqual(ModelPicker.badge(choice: .fixed(.opus), inUse: .opus).detail, "Pinned")
        XCTAssertEqual(ModelPicker.badge(choice: .fixed(.opus), inUse: .sonnet).name, "Sonnet")
        XCTAssertNil(ModelPicker.badge(choice: .fixed(.opus), inUse: .sonnet).detail)
    }

    func testSpokenRepliesReachTheApp() {
        let rig = Rig()
        var saved: [Bool] = []
        rig.ui.onSpokenRepliesChanged = { saved.append($0) }
        rig.ui.restore(modelChoice: .auto, practiceMode: false, speaksReplies: true)
        rig.model.setSpeaksReplies(true)
        rig.model.setSpeaksReplies(false)
        XCTAssertEqual(saved, [false])
    }

    func testNothingVanishesWithoutADelegate() {
        let rig = Rig()
        rig.ui.delegate = nil
        submit("open the example app", to: rig)
        XCTAssertEqual(rig.model.draft, "open the example app")
        XCTAssertEqual(rig.model.notice, AssistantViewModel.notReadyNotice)
        let request = exampleRequest()
        rig.ui.show(status: .awaitingConfirmation(request))
        rig.model.answer(request, approved: true)
        XCTAssertEqual(rig.model.notice, AssistantViewModel.notReadyNotice)
        // Not answered, so it can be asked again.
        rig.ui.show(status: .awaitingConfirmation(request))
        XCTAssertTrue(rig.ui.isShowingConfirmation)
    }

    // MARK: Command bar, marker and lifecycle

    func testAClosedBarStaysClosedUntilTheTaskEnds() {
        let rig = Rig()
        rig.ui.show(status: .thinking)
        rig.model.close()
        XCTAssertEqual(rig.delegate.calls, [])
        rig.ui.show(status: .acting("Clicking"))
        XCTAssertFalse(rig.windows.isCommandBarVisible)
        rig.ui.show(status: .finished("Done"))
        XCTAssertTrue(rig.windows.isCommandBarVisible)
    }

    func testAMarkerLeftBehindGoesWhenNoClickIsComing() {
        for status in [AssistantStatus.idle, .paused(""), .finished(""), .failed("")] {
            let rig = Rig()
            rig.ui.show(status: .acting("Clicking"))
            rig.ui.showMarker(at: ScreenPoint(x: 1, y: 2), label: "Example")
            rig.ui.show(status: .thinking)
            XCTAssertNotNil(rig.windows.marker)
            rig.ui.show(status: status)
            XCTAssertNil(rig.windows.marker)
        }
    }

    func testShutdownRefusesTheQuestionAndOpensNothingAgain() {
        let rig = Rig()
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        rig.delegate.onConfirm = { rig.ui.show(status: .thinking) }
        rig.ui.shutdown()
        XCTAssertEqual(rig.delegate.calls, ["confirm false"])
        XCTAssertFalse(rig.ui.isShowingConfirmation)
        XCTAssertNil(rig.windows.confirmation)
        rig.ui.show(status: .failed("Example"))
        rig.ui.showMarker(at: ScreenPoint(x: 1, y: 2), label: "Example")
        rig.ui.openCommandBar()
        XCTAssertFalse(rig.windows.isCommandBarVisible)
        XCTAssertNil(rig.windows.marker)
    }

    func testSleepAndUserSwitchingStopTheRecording() async {
        let names = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
        for name in names {
            let rig = Rig()
            rig.ui.start()
            rig.ui.start()
            await rig.hold()
            XCTAssertTrue(rig.speech.isRecording)
            let cancels = rig.speech.cancels
            NSWorkspace.shared.notificationCenter.post(name: name, object: nil)
            let hasStopped = await until { !rig.speech.isRecording }
            XCTAssertTrue(hasStopped)
            XCTAssertEqual(rig.speech.cancels, cancels + 1)
            rig.windows.calls = []
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            _ = await until { !rig.windows.calls.isEmpty }
            XCTAssertEqual(rig.windows.calls, ["displays"], "the second start adds nothing")
            rig.ui.shutdown()
        }
    }

    func testARegisteredHotKeyStaysAlive() throws {
        weak var weakKey: CarbonHotKey?
        var isRegistered = false
        autoreleasepool {
            let key = CarbonHotKey()
            weakKey = key
            let unusual = HoldKey(keyCode: 105, modifiers: [.control, .shift, .option, .command], displayName: "Example")
            isRegistered = key.register(unusual, onPress: {}, onRelease: {})
        }
        guard isRegistered else {
            XCTAssertNil(weakKey, "a refused key is let go")
            return
        }
        XCTAssertNotNil(weakKey)
        autoreleasepool { weakKey?.unregister() }
        XCTAssertNil(weakKey)
    }

    func testHoldKeyFilterCoversTheWholePress() {
        var filter = HoldKeyFilter(.standard)
        XCTAssertFalse(filter.isHoldKey(.modifiersChanged([.control])))
        XCTAssertFalse(filter.isHoldKey(.keyUp(keyCode: 49)))
        XCTAssertTrue(filter.isHoldKey(.keyDown(keyCode: 49, modifiers: [.control, .shift])))
        XCTAssertTrue(filter.isHoldKey(.modifiersChanged([.control])))
        XCTAssertTrue(filter.isHoldKey(.keyDown(keyCode: 49, modifiers: [.control])), "a repeat without Shift")
        XCTAssertFalse(filter.isHoldKey(.keyDown(keyCode: 49, modifiers: [.command])))
        XCTAssertFalse(filter.isHoldKey(.keyDown(keyCode: 0, modifiers: [.control])))
        XCTAssertTrue(filter.isHoldKey(.keyUp(keyCode: 49)))
        XCTAssertTrue(filter.isHoldKey(.modifiersChanged([])))
        XCTAssertFalse(filter.isHoldKey(.modifiersChanged([.shift])))
        XCTAssertFalse(filter.isHoldKey(.keyDown(keyCode: 49, modifiers: [])))
    }
}
