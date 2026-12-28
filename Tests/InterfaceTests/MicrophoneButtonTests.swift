import AppKit
import SwoopShared
import XCTest
@testable import SwoopInterface

/// The microphone button, and each way in which its recording ends.
@MainActor
final class MicrophoneButtonTests: XCTestCase {
    private func click(_ rig: Rig) async {
        rig.model.toggleMicrophone()
        await rig.ui.voiceWork?.value
    }

    // MARK: On and off

    func testOneClickListensAndTheNextSends() async {
        let rig = Rig()
        var releases = 0
        rig.ui.onTalkKeyReleased = { releases += 1 }
        await click(rig)
        XCTAssertTrue(rig.speech.isRecording)
        XCTAssertTrue(rig.model.isListening)
        XCTAssertEqual(rig.windows.calls.first, "release", "the app in front gets the keyboard back")
        XCTAssertEqual(rig.speaker.stops, 1)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(releases, 0)
        await click(rig)
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
        XCTAssertEqual(releases, 1)
    }

    func testTextThatIsNotFinalIsLeftForChecking() async {
        let rig = Rig()
        rig.speech.isFinal = false
        await click(rig)
        await click(rig)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "open the example app")
        XCTAssertEqual(rig.model.notice, VoiceSession.unfinishedNotice)
    }

    func testHearingNothingNamesTheButton() async {
        let rig = Rig()
        rig.speech.transcript = ""
        await click(rig)
        await click(rig)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.notice, VoiceSession.nothingHeardByButtonNotice)
    }

    func testAClickDuringThePermissionPromptCancels() async {
        let rig = Rig()
        rig.speech.pausesPermission = true
        rig.model.toggleMicrophone()
        let isAsking = await until { rig.speech.isAskingPermission }
        XCTAssertTrue(isAsking)
        rig.model.toggleMicrophone()
        rig.speech.answerPermission()
        await rig.ui.voiceWork?.value
        XCTAssertEqual(rig.speech.starts, 0)
        XCTAssertFalse(rig.model.isListening)
    }

    func testAClickWhileFinishingListensAgainAndASecondOneDoesNot() async {
        for (clicks, starts) in [(1, 2), (2, 1)] {
            let rig = Rig()
            rig.speech.pausesFinish = true
            rig.speech.transcript = ""
            await click(rig)
            rig.model.toggleMicrophone()
            let isFinishing = await until { rig.speech.isFinishing }
            XCTAssertTrue(isFinishing)
            for _ in 0..<clicks { rig.model.toggleMicrophone() }
            let finishing = rig.ui.voiceWork
            rig.speech.completeFinish()
            await finishing?.value
            await rig.ui.voiceWork?.value
            XCTAssertEqual(rig.speech.starts, starts)
            XCTAssertEqual(rig.model.isListening, clicks == 1)
        }
    }

    // MARK: With the talk key

    func testTheTalkKeyDoesNothingWhileTheButtonIsOn() async {
        let rig = Rig()
        var releases = 0
        rig.ui.onTalkKeyReleased = { releases += 1 }
        await click(rig)
        await rig.hold()
        await rig.letGo()
        XCTAssertTrue(rig.speech.isRecording)
        XCTAssertEqual(rig.speech.starts, 1)
        XCTAssertEqual(releases, 0)
        XCTAssertEqual(rig.delegate.calls, [])
        await click(rig)
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
    }

    func testTheButtonDoesNothingWhileTheKeyIsHeld() async {
        let rig = Rig()
        await rig.hold()
        await click(rig)
        XCTAssertTrue(rig.speech.isRecording)
        XCTAssertEqual(rig.speech.starts, 1)
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, ["submit open the example app"])
        // Nothing left over from the key keeps the button off.
        await click(rig)
        XCTAssertTrue(rig.speech.isRecording)
    }

    // MARK: Over a task

    func testClickingOnHoldsATaskAndNewWordsReplaceIt() async {
        let rig = Rig()
        rig.ui.show(status: .acting("Clicking"))
        await click(rig)
        XCTAssertEqual(rig.delegate.calls, ["talkOver"])
        XCTAssertTrue(rig.speech.isRecording)
        await click(rig)
        XCTAssertEqual(rig.delegate.calls, ["talkOver", "submit open the example app"])
    }

    func testATaskHeldByTheMouseTakesStopAndContinue() async {
        for (word, call) in [("stop", "stop"), ("continue", "resume")] {
            let rig = Rig()
            rig.speech.transcript = word
            rig.ui.show(status: .paused("you moved the mouse"))
            await click(rig)
            XCTAssertTrue(rig.model.isListening)
            await click(rig)
            XCTAssertEqual(rig.delegate.calls, ["talkOver", call])
        }
    }

    func testATaskStaysPausedWhenNothingWasSaid() async {
        let rig = Rig()
        rig.speech.transcript = ""
        rig.ui.show(status: .paused("you moved the mouse"))
        await click(rig)
        await click(rig)
        XCTAssertEqual(rig.delegate.calls, ["talkOver"])
        XCTAssertTrue(rig.model.canResume)
    }

    // MARK: Questions

    func testAQuestionTurnsItOffAndKeepsItOff() async {
        let rig = Rig()
        rig.speech.transcript = "yes"
        await click(rig)
        rig.ui.show(status: .awaitingConfirmation(exampleRequest()))
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.model.canUseMicrophone)
        await click(rig)
        XCTAssertEqual(rig.speech.starts, 1)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertTrue(rig.ui.isShowingConfirmation)
    }

    // MARK: Turned off without sending

    func testDoubleEscapeThrowsTheButtonsRecordingAwayButNotTheKeys() async {
        let rig = Rig()
        await click(rig)
        rig.ui.cancelButtonMicrophone()
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(rig.model.draft, "")

        await rig.hold()
        rig.ui.cancelButtonMicrophone()
        XCTAssertTrue(rig.speech.isRecording)
        XCTAssertEqual(rig.delegate.calls, [])
    }

    func testDoubleEscapeWhileFinishingDropsTheWords() async {
        let rig = Rig()
        rig.speech.pausesFinish = true
        await click(rig)
        rig.model.toggleMicrophone()
        _ = await until { rig.speech.isFinishing }
        rig.model.toggleMicrophone()
        let finishing = rig.ui.voiceWork
        rig.ui.cancelButtonMicrophone()
        rig.speech.completeFinish()
        await finishing?.value
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertEqual(rig.model.draft, "")
        XCTAssertEqual(rig.speech.starts, 1)
        XCTAssertFalse(rig.model.isListening)
    }

    func testStopEscapeCloseAndQuitTurnItOff() async {
        let ways: [(String, @MainActor (Rig) -> Void)] = [
            ("stop", { $0.model.stop() }), ("escape", { $0.model.escape() }), ("close", { $0.model.close() }),
            ("quit", { $0.ui.shutdown() }),
        ]
        for (name, turnOff) in ways {
            let rig = Rig()
            await click(rig)
            XCTAssertTrue(rig.model.canPressStop, name)
            turnOff(rig)
            XCTAssertFalse(rig.speech.isRecording, name)
            XCTAssertFalse(rig.model.isListening, name)
            XCTAssertFalse(rig.model.canPressStop, name)
            XCTAssertEqual(rig.model.draft, "", name)
            XCTAssertEqual(rig.delegate.calls, name == "stop" ? ["stop"] : [], name)
        }
    }

    func testSleepOfTheMacOrItsDisplayAndUserSwitchingTurnItOff() async {
        let names = [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in names {
            let rig = Rig()
            rig.ui.start()
            await click(rig)
            XCTAssertTrue(rig.speech.isRecording)
            NSWorkspace.shared.notificationCenter.post(name: name, object: nil)
            let hasStopped = await until { !rig.speech.isRecording }
            XCTAssertTrue(hasStopped, name.rawValue)
            XCTAssertEqual(rig.delegate.calls, [])
            rig.ui.shutdown()
        }
    }

    func testRecognitionThatStopsByItselfDoesNotSpeakOfAKey() async {
        let rig = Rig()
        await click(rig)
        rig.speech.event?(.ended)
        await rig.ui.voiceWork?.value
        XCTAssertEqual(rig.model.notice, VoiceSession.stoppedByButtonNotice)
        XCTAssertEqual(rig.model.draft, "open the example app")
        XCTAssertEqual(rig.delegate.calls, [])
    }

    // MARK: Time limits and "stop listening"

    /// A session whose waits last until the test ends, except where told otherwise.
    private func makeSession(
        _ speech: FakeSpeech, limit: Bool = false, quiet: Bool = false, more: Bool = false,
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) -> VoiceSession {
        func waiting(_ isOver: Bool) -> @Sendable () async throws -> Void {
            return { if !isOver { try await Task.sleep(for: .seconds(600)) } }
        }
        return VoiceSession(
            speech: speech, waitForLimit: waiting(limit), waitForQuiet: waiting(quiet), waitForMore: waiting(more), now: now)
    }

    func testTimeWithoutWordsAndTheTimeLimitSendNothing() async {
        for (isQuiet, notice) in [(true, VoiceSession.quietNotice), (false, VoiceSession.tooLongNotice)] {
            let speech = FakeSpeech()
            let session = makeSession(speech, limit: !isQuiet, quiet: isQuiet)
            var notices: [String] = []
            var sent: [String] = []
            var unfinished: [String] = []
            session.onNotice = { notices.append($0) }
            session.onTranscript = {
                sent.append($0)
                return true
            }
            session.onUnfinishedText = { unfinished.append($0) }
            session.press(from: .button)
            let hasEnded = await until { !notices.isEmpty }
            XCTAssertTrue(hasEnded)
            XCTAssertEqual(notices, [notice])
            XCTAssertEqual(sent, [])
            XCTAssertEqual(unfinished, ["open the example app"])
            XCTAssertFalse(speech.isRecording)
            XCTAssertEqual(session.state, .idle)
        }
    }

    func testTheTalkKeyHasNoLimitOnSilence() async {
        let speech = FakeSpeech()
        let session = makeSession(speech, quiet: true, more: true)
        session.press()
        await session.work?.value
        speech.partial("stop listening")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(session.state, .listening)
        session.cancel()
    }

    func testStopListeningEndsItAndSendsTheRest() async {
        for (words, expected) in [("open Chrome and stop listening", ["open Chrome"]), ("stop listening", [String]())] {
            let speech = FakeSpeech()
            speech.transcript = words
            let session = makeSession(speech, more: true)
            var sent: [String] = []
            var heard: [String] = []
            var notices: [String] = []
            session.onTranscript = {
                sent.append($0)
                return true
            }
            session.onHeard = { heard.append($0) }
            session.onNotice = { notices.append($0) }
            session.press(from: .button)
            await session.work?.value
            speech.partial(words)
            let hasEnded = await until { session.state == .idle }
            XCTAssertTrue(hasEnded)
            XCTAssertEqual(sent, expected)
            XCTAssertEqual(heard, expected)
            XCTAssertEqual(notices, [])
            XCTAssertFalse(speech.isRecording)
        }
    }

    func testStopListeningAfterAPauseNeedsNoAnd() async {
        for (pause, isOff) in [(Duration.seconds(2), true), (Duration.milliseconds(200), false)] {
            let speech = FakeSpeech()
            speech.transcript = "open Chrome stop listening"
            var time = ContinuousClock.now
            let session = makeSession(speech, more: true, now: { time })
            var sent: [String] = []
            session.onTranscript = {
                sent.append($0)
                return true
            }
            session.press(from: .button)
            await session.work?.value
            time += .milliseconds(300)
            speech.partial("open Chrome")
            time += pause
            speech.partial("open Chrome stop")
            time += .milliseconds(200)
            speech.partial("open Chrome stop listening")
            if isOff {
                let hasEnded = await until { session.state == .idle }
                XCTAssertTrue(hasEnded)
            } else {
                try? await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(session.state, .listening)
            }
            XCTAssertEqual(sent, isOff ? ["open Chrome"] : [])
            session.cancel()
        }
    }

    func testStopListeningInWordsToWriteDownSendsNothing() async {
        let speech = FakeSpeech()
        speech.transcript = "tell Sam I am late and stop listening"
        let session = makeSession(speech, more: true)
        var sent: [String] = []
        var unfinished: [String] = []
        session.onTranscript = {
            sent.append($0)
            return true
        }
        session.onUnfinishedText = { unfinished.append($0) }
        session.press(from: .button)
        await session.work?.value
        speech.partial(speech.transcript)
        let hasEnded = await until { session.state == .idle }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(sent, [])
        XCTAssertEqual(unfinished, [speech.transcript])
    }

    func testSayingStopListeningAndClickingSendsOnlyTheRest() async {
        for (words, calls) in [
            ("open Chrome and stop listening", ["submit open Chrome"]), ("stop listening", [String]()),
            ("tell Sam to stop listening", ["submit tell Sam to stop listening"]),
            ("tell Sam I am late and stop listening", ["submit tell Sam I am late and stop listening"]),
        ] {
            let rig = Rig()
            rig.speech.transcript = words
            await click(rig)
            await click(rig)
            XCTAssertEqual(rig.delegate.calls, calls, words)
            XCTAssertEqual(rig.model.draft, "", words)
            XCTAssertNil(rig.model.notice, words)
        }
    }

    func testTheTalkKeySendsStopListeningAsItIs() async {
        let rig = Rig()
        rig.speech.transcript = "open Chrome and stop listening"
        await rig.hold()
        await rig.letGo()
        XCTAssertEqual(rig.delegate.calls, ["submit open Chrome and stop listening"])
    }

    func testAClickJustAfterStopListeningDoesNotTurnItOnAgain() async {
        for status in [AssistantStatus.idle, .paused("you moved the mouse")] {
            let rig = Rig()
            rig.speech.pausesFinish = true
            rig.speech.transcript = "stop listening"
            rig.ui.show(status: status)
            await click(rig)
            rig.speech.partial("stop listening")
            let isFinishing = await until { rig.speech.isFinishing }
            XCTAssertTrue(isFinishing)
            rig.model.toggleMicrophone()
            let finishing = rig.ui.voiceWork
            rig.speech.completeFinish()
            await finishing?.value
            await rig.ui.voiceWork?.value
            XCTAssertEqual(rig.speech.starts, 1)
            XCTAssertFalse(rig.model.isListening)
            await click(rig)
            XCTAssertTrue(rig.model.isListening, "a later click works")
        }
    }

    // MARK: Coming on

    func testListeningIsShownOnlyOnceTheMicrophoneIsSteady() async {
        let rig = Rig()
        rig.speech.pausesSteady = true
        rig.model.toggleMicrophone()
        let isSettling = await until { rig.speech.isSettling }
        XCTAssertTrue(isSettling)
        XCTAssertFalse(rig.model.isListening)
        rig.speech.becomeSteady()
        await rig.ui.voiceWork?.value
        XCTAssertTrue(rig.model.isListening)
        XCTAssertEqual(rig.speech.starts, 1)
    }

    func testAClickBeforeTheMicrophoneIsSteadyCancels() async {
        let rig = Rig()
        rig.speech.pausesSteady = true
        rig.model.toggleMicrophone()
        _ = await until { rig.speech.isSettling }
        rig.model.toggleMicrophone()
        XCTAssertFalse(rig.speech.isRecording)
        rig.speech.becomeSteady()
        await rig.ui.voiceWork?.value
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(rig.delegate.calls, [])
        XCTAssertNil(rig.model.notice)
    }

    func testAMicrophoneThatNeverSettlesIsTurnedOff() async {
        let rig = Rig()
        rig.speech.failsToSettle = true
        await click(rig)
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(rig.model.notice, VoiceSession.failedNotice)
    }

    // MARK: Locking the screen

    /// With a made-up name, so that no other app takes the screen to be locked.
    func testALockIsHeardUntilStopped() async {
        let name = "swoop.example.lock"
        var locks = 0
        let watcher = LockWatcher(names: [name]) { locks += 1 }
        let center = DistributedNotificationCenter.default()
        center.postNotificationName(Notification.Name(name), object: nil, userInfo: nil, deliverImmediately: true)
        let isHeard = await until { locks == 1 }
        XCTAssertTrue(isHeard)
        watcher.stop()
        center.postNotificationName(Notification.Name(name), object: nil, userInfo: nil, deliverImmediately: true)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(locks, 1)
        XCTAssertEqual(LockWatcher.lockNames, ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"])
    }

    func testLockingTheScreenThrowsTheRecordingAway() async {
        let rig = Rig()
        rig.ui.start()
        await click(rig)
        rig.ui.lockWatcher?.locked(Notification(name: Notification.Name("com.apple.screenIsLocked")))
        XCTAssertFalse(rig.speech.isRecording)
        XCTAssertFalse(rig.model.isListening)
        XCTAssertEqual(rig.delegate.calls, [])
        rig.ui.shutdown()
        XCTAssertNil(rig.ui.lockWatcher)
    }

    // MARK: Signs, clicks and the device

    func testOnlyTheLastAnnouncementsAreKept() async {
        let rig = Rig()
        await click(rig)
        for number in 1...5 { rig.model.notify("Notice \(number).") }
        XCTAssertEqual(rig.windows.announced, [])
        rig.model.close()
        XCTAssertEqual(rig.windows.announced, ["Notice 3. Notice 4. Notice 5."])
    }

    func testTheSignsForOnAndOffDiffer() throws {
        let on = try XCTUnwrap(MenuBarController.image(isMicrophoneOn: true))
        let off = try XCTUnwrap(MenuBarController.image(isMicrophoneOn: false))
        XCTAssertEqual(on.accessibilityDescription, "Swoop, microphone on")
        XCTAssertEqual(off.accessibilityDescription, "Swoop")
        for isOn in [true, false] {
            let symbol = MicrophoneButton.symbol(isOn: isOn)
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
        }
    }

    func testTheFirstClickOnTheBarCounts() throws {
        _ = NSApplication.shared
        _ = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        let windows = AppKitWindows(model: AssistantViewModel())
        windows.showCommandBar(takingKeyboard: false)
        let view = try XCTUnwrap(windows.bar?.contentView)
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        windows.hideCommandBar()
    }

    func testAMicrophoneThatChangedAtTheStartNeverGivesAFinalText() async {
        let transcript = Transcript()
        XCTAssertTrue(transcript.startAgain(isListening: true))
        XCTAssertEqual(
            transcript.apply(.recognised(text: "delete the drafts", isFinal: false, failed: false)),
            .partial("delete the drafts"))
        XCTAssertFalse(transcript.startAgain(isListening: true), "words were heard, so what is missing could change them")
        _ = transcript.apply(.recognised(text: "delete the drafts", isFinal: true, failed: false))
        let result = await transcript.result(timeout: .milliseconds(10))
        XCTAssertEqual(result, SpokenText(text: "delete the drafts", isFinal: false))
        XCTAssertNotNil(transcript.doubt)
    }

    func testAMicrophoneThatChangedBeforeListeningWasShownLosesNothing() async {
        let transcript = Transcript()
        XCTAssertTrue(transcript.startAgain(isListening: false))
        _ = transcript.apply(.recognised(text: "open the example app", isFinal: true, failed: false))
        let result = await transcript.result(timeout: .milliseconds(10))
        XCTAssertEqual(result, SpokenText(text: "open the example app", isFinal: true))
    }
}
