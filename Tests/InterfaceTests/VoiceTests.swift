import SwoopShared
import XCTest
@testable import SwoopInterface

@MainActor
final class VoiceTests: XCTestCase {
    func testNothingIsAskedOrRecordedUntilTheKeyIsHeld() async {
        let rig = Rig()
        // Time for any work that was started by mistake.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(rig.hotKey.isRegistered)
        XCTAssertEqual(rig.speech.permissionRequests, 0)
        XCTAssertEqual(rig.speech.starts, 0)
    }

    func testHoldSpeakAndReleaseSubmits() async {
        let rig = Rig()
        await rig.hold()
        XCTAssertTrue(rig.speech.isRecording)
        XCTAssertTrue(rig.model.isListening)
        rig.speech.partial("open the")
        XCTAssertEqual(rig.model.statusLine.text, "open the")
        await rig.letGo()
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
    }

    func testSilenceSubmitsNothing() async {
        let rig = Rig()
        rig.speech.transcript = ""
        await rig.hold()
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testReleaseBeforePermissionNeverRecords() async {
        let rig = Rig()
        rig.hotKey.press()
        rig.hotKey.release()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(rig.speech.starts, 0)
        XCTAssertFalse(rig.model.isListening)
    }

    func testUnsupportedLanguageNeverAsksOrRecords() async {
        let rig = Rig()
        rig.speech.isOnDeviceSupported = false
        await rig.hold()
        XCTAssertEqual(rig.speech.permissionRequests, 0)
        XCTAssertEqual(rig.speech.starts, 0)
        XCTAssertEqual(rig.model.notice, VoiceSession.unsupportedNotice)
    }

    func testDeniedAndFailedStarts() async {
        let rig = Rig()
        rig.speech.granted = false
        await rig.hold()
        XCTAssertEqual(rig.model.notice, VoiceSession.deniedNotice)
        XCTAssertEqual(rig.speech.starts, 0)
        rig.hotKey.release()
        rig.speech.granted = true
        rig.speech.failsToStart = true
        await rig.hold()
        XCTAssertEqual(rig.model.notice, VoiceSession.failedNotice)
        XCTAssertFalse(rig.model.isListening)
    }

    func testSpokenYesNeverApproves() async {
        let rig = Rig()
        rig.speech.transcript = "yes"
        await rig.hold()
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        XCTAssertFalse(rig.speech.isRecording)
        await rig.letGo()
        await rig.hold()
        XCTAssertEqual(rig.speech.starts, 1)
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testEscapeThrowsTheRecordingAway() async {
        let rig = Rig()
        await rig.hold()
        rig.model.escape()
        await rig.letGo()
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testTalkingDuringATaskHoldsItAndNewWordsReplaceIt() async {
        let rig = Rig()
        rig.ui.show(status: .acting("Clicking"))
        await rig.hold()
        XCTAssertEqual(rig.delegate.calls, ["talkOver"])
        XCTAssertEqual(rig.speech.starts, 1)
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, ["talkOver", "submit open the example app"])
    }

    func testStopAndContinueSaidOverATask() async {
        for (word, call) in [("Stop.", "stop"), ("continue", "resume"), ("Resume", "resume")] {
            let rig = Rig()
            rig.speech.transcript = word
            rig.ui.show(status: .paused("example"))
            await rig.hold()
            await rig.letGo()
            XCTAssertEqual(rig.delegate.calls, ["talkOver", call])
        }
    }

    func testWordsThatMeanHaltNeverStartANewTask() async {
        for (word, calls) in [("Wait.", ["talkOver"]), ("never mind", ["talkOver", "stop"])] {
            let rig = Rig()
            rig.speech.transcript = word
            rig.ui.show(status: .paused("example"))
            await rig.hold()
            await rig.letGo()
            XCTAssertEqual(rig.delegate.calls, calls)
        }
    }

    func testOnlyAWholeSoundingNameIsNotWaitedFor() {
        for text in ["open Chrome", "open Google Chrome.", "open Chrome and open Spotify"] {
            XCTAssertFalse(VoiceSession.mayGoOn(text), text)
        }
        for text in ["open Google", "Open Google.", "open google please", "open Chrome and", "open Chrome then"] {
            XCTAssertTrue(VoiceSession.mayGoOn(text), text)
        }
    }

    func testOnlyWordsThatMayRunUnfinishedAreHurried() async {
        for (allowed, text, hurried) in [
            (true, "open Chrome", true), (true, "open Google", false), (false, "open Chrome", false),
        ] {
            let speech = FakeSpeech()
            speech.transcript = text
            let session = VoiceSession(speech: speech)
            session.mayRunUnfinished = { _ in allowed }
            session.press()
            await session.work?.value
            session.release()
            await session.work?.value
            XCTAssertEqual(speech.wasHurried, hurried, text)
        }
    }

    func testTalkingStopsSpeech() async {
        let rig = Rig()
        await rig.hold()
        XCTAssertEqual(rig.speaker.stops, 1)
        rig.ui.shutdown()
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.hotKey.isRegistered)
    }

    func testALostReleaseStopsAtTheTimeLimit() async {
        let speech = FakeSpeech()
        let session = VoiceSession(speech: speech, waitForLimit: {})
        var notices: [String] = []
        var sent: [String] = []
        var unfinished: [String] = []
        session.onTranscript = {
            sent.append($0)
            return true
        }
        session.onUnfinishedText = { unfinished.append($0) }
        let stopped = expectation(description: "stopped")
        session.onNotice = {
            notices.append($0)
            stopped.fulfill()
        }
        session.press()
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertFalse(speech.isRecording)
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(notices, [VoiceSession.tooLongNotice])
        XCTAssertEqual(sent, [])
        XCTAssertEqual(unfinished, ["open the example app"])
        XCTAssertEqual(speech.starts, 1)
    }

    func testTakenHotKeyIsReported() {
        let rig = Rig()
        rig.hotKey.succeeds = false
        rig.ui.registerHoldKey()
        XCTAssertEqual(rig.model.notice?.contains("Control+Shift+Space"), true)
    }
}
