import SwoopDesign
import SwoopShared
import XCTest
@testable import SwoopInterface

@MainActor
final class ViewModelTests: XCTestCase {
    func testSubmitTrimsClearsAndReleasesTheKeyboard() {
        let rig = Rig()
        rig.model.draft = "  open the example app \n"
        rig.model.submit()
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
        XCTAssertEqual(rig.model.draft, "")
        XCTAssertTrue(rig.windows.calls.contains("release"))
    }

    func testEmptyAndBusySubmitsAreIgnored() {
        let rig = Rig()
        rig.model.draft = "   "
        rig.model.submit()
        rig.ui.show(status: .thinking)
        rig.model.draft = "another"
        rig.model.submit()
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "another")
    }

    func testEscapeClosesWhenIdleAndStopsWhenRunning() {
        let rig = Rig()
        rig.model.escape()
        XCTAssertEqual(rig.windows.calls, ["hideBar"])
        XCTAssertEqual(rig.delegate.calls, [])
        for status in [AssistantStatus.thinking, .acting("Clicking"), .paused("you moved the mouse")] {
            rig.ui.show(status: status)
            rig.model.escape()
        }
        XCTAssertEqual(rig.delegate.calls, ["stop", "stop", "stop"])
    }

    func testResumeOnlyWhenPaused() {
        let rig = Rig()
        rig.model.resume()
        rig.ui.show(status: .paused(""))
        XCTAssertTrue(rig.model.canResume)
        rig.model.resume()
        XCTAssertEqual(rig.delegate.calls, ["resume"])
    }

    func testBusyStatusReleasesTheKeyboardAndShowsTheBar() {
        let rig = Rig()
        rig.ui.show(status: .acting("Clicking Play"))
        XCTAssertEqual(rig.windows.calls, ["release", "bar"])
    }

    func testConfirmationAnswersOnceAndTellsTheApp() {
        let rig = Rig()
        var showing: [Bool] = []
        rig.ui.onConfirmationShowingChanged = { showing.append($0) }
        let request = exampleRequest()
        rig.ui.show(status: .awaitingConfirmation(request))
        XCTAssertTrue(rig.ui.isShowingConfirmation)
        XCTAssertEqual(rig.windows.confirmation, request)

        rig.model.answer(UUID(), approved: true)
        XCTAssertEqual(rig.delegate.calls, [])

        rig.model.answer(request.id, approved: true)
        rig.model.answer(request.id, approved: true)
        rig.ui.show(status: .awaitingConfirmation(request))
        XCTAssertEqual(rig.delegate.calls, ["confirm true"])
        XCTAssertNil(rig.windows.confirmation)
        XCTAssertEqual(showing, [true, false])
    }

    func testEscapeAndStopRefuseAConfirmation() {
        let rig = Rig()
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        rig.model.escape()
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        rig.model.stop()
        XCTAssertEqual(rig.delegate.calls, ["confirm false", "confirm false", "stop"])
    }

    func testSubmittingNeverApproves() {
        let rig = Rig()
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        rig.model.draft = "yes"
        rig.model.submit()
        rig.model.submitSpoken("yes")
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertTrue(rig.ui.isShowingConfirmation)
    }

    func testMovingOnHidesTheCard() {
        let rig = Rig()
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        rig.ui.show(status: .idle)
        XCTAssertNil(rig.windows.confirmation)
        XCTAssertFalse(rig.ui.isShowingConfirmation)
    }

    func testPickerListsAutoThenAvailableTiersAndMarksFable() {
        let options = ModelPicker.options(available: [.fable, .haiku])
        XCTAssertEqual(options.map(\.title), ["Auto", "Haiku", "Fable (may cost extra)"])
        XCTAssertEqual(options.map(\.choice), [.auto, .fixed(.haiku), .fixed(.fable)])
        XCTAssertEqual(ModelPicker.options(available: []).map(\.title), ["Auto"])
    }

    func testChoosingAModel() {
        let rig = Rig()
        rig.ui.showAvailableModels([.haiku, .opus])
        rig.model.setModelChoice(.fixed(.fable))
        rig.model.setModelChoice(.fixed(.opus))
        rig.model.setModelChoice(.fixed(.opus))
        XCTAssertEqual(rig.delegate.calls, ["model opus"])
        rig.ui.showAvailableModels([.haiku])
        XCTAssertEqual(rig.model.modelChoice, .auto)
        XCTAssertEqual(rig.delegate.calls, ["model opus", "model auto"])
    }

    func testBadgeShowsTheModelInUse() {
        XCTAssertEqual(ModelPicker.badge(choice: .auto, inUse: nil).name, "Auto")
        XCTAssertEqual(ModelPicker.badge(choice: .auto, inUse: .sonnet).name, "Sonnet")
        XCTAssertEqual(ModelPicker.badge(choice: .auto, inUse: .sonnet).detail, "Auto")
        XCTAssertEqual(ModelPicker.badge(choice: .fixed(.opus), inUse: nil).detail, "Pinned")
        XCTAssertEqual(ModelPicker.badge(choice: .fixed(.fable), inUse: nil).detail, "may cost extra")
    }

    func testPracticeModeAndRestore() {
        let rig = Rig()
        rig.ui.restore(modelChoice: .fixed(.sonnet), practiceMode: true, speaksReplies: false)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertTrue(rig.model.isPracticeMode)
        rig.model.setPracticeMode(true)
        rig.model.setPracticeMode(false)
        XCTAssertEqual(rig.delegate.calls, ["practice false"])
    }

    func testSpokenRepliesAreOffUntilTurnedOn() {
        let rig = Rig()
        XCTAssertFalse(rig.model.speaksReplies)
        rig.ui.show(status: .finished("First"))
        XCTAssertEqual(rig.speaker.spoken, [])
        rig.ui.perform(.spokenReplies(true))
        rig.ui.show(status: .finished("Second"))
        rig.ui.show(status: .finished("Second"))
        rig.ui.show(status: .failed(""))
        XCTAssertEqual(rig.speaker.spoken, ["Second", "Something went wrong"])
        XCTAssertEqual(rig.windows.announced, ["First", "Second", "Something went wrong"])
        rig.ui.perform(.spokenReplies(false))
        XCTAssertEqual(rig.speaker.stops, 1)
    }

    func testStatusLines() {
        func line(_ status: AssistantStatus) -> StatusLine {
            StatusLine.make(status: status, isListening: false, heard: "")
        }
        XCTAssertEqual(line(.idle).text, "Ready")
        XCTAssertEqual(line(.thinking).text, "Thinking")
        XCTAssertEqual(line(.acting("Typing")).text, "Typing")
        XCTAssertEqual(line(.paused("")).text, "Paused")
        XCTAssertEqual(line(.paused("mouse")).text, "Paused: mouse")
        XCTAssertEqual(line(.finished("")).tone, .success)
        XCTAssertEqual(line(.failed("No")).tone, .danger)
        XCTAssertEqual(line(.awaitingConfirmation(exampleRequest())).tone, .warning)
        XCTAssertEqual(line(.listening).text, "Listening")
        XCTAssertEqual(StatusLine.make(status: .idle, isListening: true, heard: "open").text, "open")
    }

    func testMenu() {
        let rig = Rig()
        rig.ui.showAvailableModels([.haiku])
        rig.ui.perform(.practiceMode(true))
        rig.ui.perform(.choose(.fixed(.haiku)))
        let menu = MenuEntry.menu(for: rig.model, permissionsTitle: "Permissions: example")
        XCTAssertEqual(
            menu.filter { !$0.isSeparator }.map(\.title),
            ["Open command bar", "Model", "Practice mode", "Spoken replies", "Permissions: example", "Quit Swoop"]
        )
        let models = menu.first { $0.title == "Model" }?.children ?? []
        XCTAssertEqual(models.map(\.isOn), [false, true])
        let practice = menu.first { $0.title == "Practice mode" }
        XCTAssertEqual(practice?.isOn, true)
        XCTAssertEqual(practice?.command, .practiceMode(false))
        rig.ui.perform(.openCommandBar)
        XCTAssertEqual(rig.windows.calls.last, "bar+keyboard")
    }

    func testMarkerIsPassedThrough() {
        let rig = Rig()
        rig.ui.showMarker(at: ScreenPoint(x: 10, y: 20), label: "Example")
        XCTAssertEqual(rig.windows.marker, ScreenPoint(x: 10, y: 20))
        rig.ui.hideMarker()
        XCTAssertNil(rig.windows.marker)
    }

    func testDestructiveLabels() {
        func request(_ label: String) -> ConfirmationRequest {
            ConfirmationRequest(title: "t", detail: "d", confirmLabel: label)
        }
        XCTAssertTrue(ConfirmationView.isDestructive(request("Delete")))
        XCTAssertFalse(ConfirmationView.isDestructive(request("Send")))
    }
}
