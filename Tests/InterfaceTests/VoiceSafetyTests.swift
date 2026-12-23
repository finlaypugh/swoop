import Speech
import SwoopShared
import XCTest
@testable import SwoopInterface

/// Speech that is cut off, late or interrupted.
@MainActor
final class VoiceSafetyTests: XCTestCase {
    func testCutOffSpeechIsNeverSent() async {
        let rig = Rig()
        rig.speech.transcript = "delete the draft called Old, not"
        rig.speech.isFinal = false
        await rig.hold()
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "delete the draft called Old, not")
        XCTAssertEqual(rig.model.notice, VoiceSession.unfinishedNotice)
        XCTAssertFalse(rig.model.isListening)

        // Saying it again in full replaces the unfinished version.
        rig.speech.transcript = "open the example app"
        rig.speech.isFinal = true
        await rig.hold()
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
        XCTAssertEqual(rig.model.draft, "")
    }

    func testUnfinishedSpeechKeepsTypedText() {
        let rig = Rig()
        rig.model.draft = "open"
        rig.model.keepForChecking("the example")
        XCTAssertEqual(rig.model.draft, "open the example")
        rig.model.submitSpoken("something else")
        XCTAssertEqual(rig.model.draft, "open the example")
    }

    func testRecognitionThatEndsWhileTheKeyIsHeldStartsAgain() async {
        let rig = Rig()
        rig.speech.transcript = "open the example app"
        await rig.hold()
        rig.speech.event?(.ended)
        XCTAssertEqual(rig.speech.starts, 2)
        XCTAssertTrue(rig.model.isListening)
        rig.speech.transcript = "and scroll down"
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app and scroll down"])
    }

    func testWordsLostBeforeARestartAreNeverSent() async {
        let rig = Rig()
        rig.speech.isFinal = false
        await rig.hold()
        rig.speech.event?(.ended)
        rig.speech.isFinal = true
        rig.speech.transcript = ""
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "open the example app")
    }

    func testADeviceChangeTurnsTheMicrophoneOff() async {
        for (event, notice) in [(SpeechEvent.deviceChanged, VoiceSession.deviceNotice)] {
            let rig = Rig()
            await rig.hold()
            rig.speech.event?(event)
            XCTAssertFalse(rig.model.isListening)
            await rig.ui.voiceWork?.value
            XCTAssertFalse(rig.speech.isRecording)
            XCTAssertEqual(rig.model.notice, notice)
            XCTAssertTrue(rig.windows.announced.contains(notice))
            await rig.letGo()
            XCTAssertEqual(rig.delegate.calls, [], "even a final text is not sent, because words may be missing")
            XCTAssertEqual(rig.model.draft, "open the example app")
            XCTAssertEqual(rig.speech.starts, 1)
        }
    }

    func testNothingHeardIsSaid() async {
        let rig = Rig()
        rig.speech.transcript = " "
        await rig.hold()
        await rig.letGo()
        XCTAssertEqual(rig.model.notice, VoiceSession.nothingHeardNotice)
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testEachProblemHasItsOwnNotice() async {
        let rig = Rig()
        rig.speech.granted = false
        rig.speech.denial = .speechDenied
        await rig.hold()
        XCTAssertEqual(rig.model.notice, VoiceSession.speechDeniedNotice)
        rig.hotKey.release()
        rig.speech.granted = true
        rig.speech.failsToStart = true
        rig.speech.startError = .recognitionUnavailable
        await rig.hold()
        XCTAssertEqual(rig.model.notice, VoiceSession.unavailableNotice)
    }

    func testConfirmationWhileFinishingDropsTheText() async {
        let rig = Rig()
        rig.speech.pausesFinish = true
        rig.speech.transcript = "yes"
        await rig.hold()
        rig.hotKey.release()
        let isFinishing = await until { rig.speech.isFinishing }
        XCTAssertTrue(isFinishing)
        XCTAssertEqual(rig.model.statusLine.text, "Finishing what you said")
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        rig.speech.completeFinish()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "")
        XCTAssertTrue(rig.ui.isShowingConfirmation)
    }

    func testReleaseDuringThePermissionPromptNeverRecords() async {
        let rig = Rig()
        rig.speech.pausesPermission = true
        rig.hotKey.press()
        let isAsking = await until { rig.speech.isAskingPermission }
        XCTAssertTrue(isAsking)
        rig.hotKey.release()
        rig.speech.answerPermission()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(rig.speech.starts, 0)
        XCTAssertFalse(rig.model.isListening)
    }

    func testPressWhileFinishingStartsAgainIfStillHeld() async {
        let rig = Rig()
        rig.speech.pausesFinish = true
        rig.speech.transcript = ""
        await rig.hold()
        rig.hotKey.release()
        _ = await until { rig.speech.isFinishing }
        rig.hotKey.press()
        XCTAssertEqual(rig.speech.starts, 1)
        rig.speech.completeFinish()
        let hasRestarted = await until { rig.speech.starts == 2 }
        XCTAssertTrue(hasRestarted)
        XCTAssertTrue(rig.model.isListening)
    }

    func testPressWhileFinishingDoesNotRecordOverASentCommand() async {
        let rig = Rig()
        rig.speech.pausesFinish = true
        await rig.hold()
        rig.hotKey.release()
        _ = await until { rig.speech.isFinishing }
        rig.hotKey.press()
        rig.speech.completeFinish()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
        XCTAssertEqual(rig.speech.starts, 1)
        XCTAssertEqual(rig.model.notice, VoiceSession.alreadySentNotice)
    }

    func testALateFinishLeavesANewerRecordingAlone() async {
        let rig = Rig()
        rig.speech.pausesFinish = true
        await rig.hold()
        let oldEvent = rig.speech.event
        rig.hotKey.release()
        _ = await until { rig.speech.isFinishing }
        rig.model.escape()
        await rig.hold()
        XCTAssertEqual(rig.speech.starts, 2)
        oldEvent?(.ended)
        rig.speech.completeFinish()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(rig.speech.isRecording)
        XCTAssertTrue(rig.model.isListening)
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testStartingATaskTurnsTheMicrophoneOff() async {
        let typed = Rig()
        await typed.hold()
        typed.model.draft = "open the example app"
        typed.model.submit()
        XCTAssertFalse(typed.speech.isRecording)

        for status in [AssistantStatus.thinking, .acting("Clicking"), .paused("")] {
            let rig = Rig()
            await rig.hold()
            rig.ui.show(status: status)
            XCTAssertFalse(rig.speech.isRecording)
            XCTAssertFalse(rig.model.isListening)
        }
    }

    func testClosingTheBarTurnsTheMicrophoneOff() async {
        let rig = Rig()
        await rig.hold()
        rig.model.close()
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.windows.isCommandBarVisible)
    }

    func testAResultIsNotReadIntoTheOpenMicrophone() async {
        let rig = Rig()
        rig.ui.perform(.spokenReplies(true))
        await rig.hold()
        rig.speech.partial("open the")
        rig.ui.show(status: .finished("Example result"))
        XCTAssertEqual(rig.speaker.spoken, [])
        XCTAssertEqual(rig.windows.announced, [])
        await rig.letGo()
        XCTAssertEqual(rig.windows.announced, ["Example result"])
    }

    func testANoticeWhileListeningIsKeptAndReadOutAfterwards() async {
        let rig = Rig()
        rig.ui.showAvailableModels([.haiku, .opus])
        rig.model.setModelChoice(.fixed(.opus))
        rig.speech.isFinal = false
        await rig.hold()
        rig.ui.showAvailableModels([.haiku])
        rig.ui.show(status: .finished("Example result"))
        rig.model.notify("Example notice")
        rig.speech.partial("open the")
        XCTAssertEqual(rig.model.notice, "Example notice")
        XCTAssertEqual(rig.windows.announced, [])
        await rig.letGo()
        XCTAssertEqual(rig.windows.announced.count, 2)
        let held = rig.windows.announced.first ?? ""
        for part in ["Opus", "Example result", "Example notice"] { XCTAssertTrue(held.contains(part), part) }
        XCTAssertEqual(rig.windows.announced.last, VoiceSession.unfinishedNotice)
    }

    // MARK: Apple Speech, without a microphone

    func testWordsDroppedAfterAPauseAreKeptAndSent() async {
        for (before, after) in [("don't delete the drafts", "archive them"), ("don't", "delete the drafts")] {
            let transcript = Transcript()
            let start = ContinuousClock.now
            _ = transcript.apply(.recognised(text: before, isFinal: false, failed: false), at: start)
            let event = transcript.apply(
                .recognised(text: after, isFinal: false, failed: false), at: start + .seconds(3)
            )
            XCTAssertEqual(event, .partial(before + " " + after))
            _ = transcript.apply(.recognised(text: after, isFinal: true, failed: false), at: start + .seconds(4))
            let result = await transcript.result(timeout: .milliseconds(10))
            XCTAssertEqual(result, SpokenText(text: before + " " + after, isFinal: true))
        }
    }

    func testTellingANewStartFromACorrection() {
        func startsAgain(_ old: String, _ new: String, afterPause: Bool = false) -> Bool {
            Transcript.startsAgain(new, after: old, afterPause: afterPause)
        }
        XCTAssertTrue(startsAgain("don't delete the drafts", "archive"))
        XCTAssertTrue(startsAgain("don't delete", "archive them"))
        XCTAssertTrue(startsAgain("delete a and keep the others", "delete b", afterPause: true))
        XCTAssertFalse(startsAgain("", "open"))
        XCTAssertFalse(startsAgain("oh", "open"))
        XCTAssertFalse(startsAgain("open the", "Open the example"))
        XCTAssertFalse(startsAgain("open the example", "Open the example app.", afterPause: true))
        XCTAssertFalse(startsAgain("open the example up", "Open the example app", afterPause: true))
    }

    func testRecognitionMustStayOnThisMac() {
        XCTAssertTrue(AppleSpeechRecognizer.makeRequest().requiresOnDeviceRecognition)
    }

    func testTranscriptIsFinalOnlyWithoutAnError() async {
        func result(_ updates: [SpeechUpdate]) async -> SpokenText {
            let transcript = Transcript()
            for update in updates { _ = transcript.apply(update) }
            return await transcript.result(timeout: .milliseconds(10))
        }
        let part = SpeechUpdate.recognised(text: "open", isFinal: false, failed: false)
        let complete = await result([part, .recognised(text: "open it", isFinal: true, failed: false)])
        XCTAssertEqual(complete, SpokenText(text: "open it", isFinal: true))
        let failed = await result([part, .recognised(text: nil, isFinal: false, failed: true)])
        XCTAssertEqual(failed, SpokenText(text: "open", isFinal: false))
        let emptied = await result([part, .recognised(text: "", isFinal: true, failed: false)])
        XCTAssertEqual(emptied, SpokenText(text: "open", isFinal: false))
        let timedOut = await result([part])
        XCTAssertEqual(timedOut, SpokenText(text: "open", isFinal: false))
    }

    func testTranscriptReportsEvents() {
        let transcript = Transcript()
        XCTAssertEqual(
            transcript.apply(.recognised(text: "open", isFinal: false, failed: false)), .partial("open")
        )
        XCTAssertEqual(transcript.apply(.deviceChanged), .deviceChanged)
        XCTAssertEqual(transcript.apply(.recognised(text: nil, isFinal: false, failed: true)), .ended)
        XCTAssertNil(transcript.apply(.recognised(text: "late", isFinal: false, failed: false)))
    }

    func testLanguageFallsBackToTheSameLanguageAndScript() {
        let supported = Set(["en-GB", "en-US", "de-DE", "zh-CN", "zh-TW"].map { Locale(identifier: $0) })
        func first(_ identifier: String) -> String? {
            SpeechLocale.candidates(for: Locale(identifier: identifier), supported: supported).first?.identifier
        }
        XCTAssertEqual(first("en_GB"), "en-GB")
        XCTAssertEqual(first("en_DE"), "en-US")
        XCTAssertEqual(first("de_AT"), "de-DE")
        XCTAssertEqual(first("zh-Hant_TW"), "zh-TW")
        XCTAssertNil(first("fr_FR"))
    }
}
