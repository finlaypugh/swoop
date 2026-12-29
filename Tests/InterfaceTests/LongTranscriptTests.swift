import XCTest
@testable import SwoopInterface

/// What a recording of several minutes makes of Speech's reports. The sequences follow what others saw Speech do.
@MainActor
final class LongTranscriptTests: XCTestCase {
    private let start = ContinuousClock.now
    private var events: [SpeechEvent] = []

    private func at(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(Int(seconds * 1000))) }

    private func make() -> LongTranscript {
        events = []
        return LongTranscript(at: start) { [weak self] in self?.events.append($0) }
    }

    private func heard(_ text: String, phraseEnd: Bool = false, final: Bool = false) -> LongTranscript.Update {
        .recognised(text: text, isPhraseEnd: phraseEnd, isFinal: final)
    }

    func testTheTextIsHandedOnAsItIs() {
        let transcript = make()
        XCTAssertEqual(transcript.apply(heard("open"), at: at(1)), .goOn)
        XCTAssertEqual(transcript.apply(heard("open Mail"), at: at(1.2)), .goOn)
        XCTAssertEqual(transcript.apply(heard("open Mail", phraseEnd: true), at: at(3)), .goOn)
        // Speech starts its text again by itself.
        XCTAssertEqual(transcript.apply(heard("close"), at: at(5)), .goOn)
        XCTAssertEqual(events, [
            .long(.words("open", .partial)), .long(.words("open Mail", .partial)),
            .long(.words("open Mail", .phraseEnd)), .long(.words("close", .partial)),
        ])
    }

    func testAnEndByItselfRenewsTheRequest() {
        let transcript = make()
        _ = transcript.apply(heard("open Mail"), at: at(1))
        // Empty after words: nothing is taken back.
        XCTAssertEqual(transcript.apply(heard("", final: true), at: at(4)), .renew)
        transcript.startAgain(at: at(4))
        XCTAssertEqual(events.suffix(2), [.long(.words("open Mail", .phraseEnd)), .long(.startedAgain)])
        XCTAssertEqual(transcript.text, "")
        // "No speech detected" after silence.
        XCTAssertEqual(transcript.apply(.failed(domain: "kAFAssistantErrorDomain", code: 1110), at: at(20)), .renewLater(.milliseconds(300)))
    }

    func testItGivesUpWhenSpeechDoesNotWork() {
        let transcript = make()
        let nothing = LongTranscript.Update.failed(domain: "kAFAssistantErrorDomain", code: 1110)
        // Not at once, and more slowly the second time.
        XCTAssertEqual(transcript.apply(nothing, at: at(1)), .renewLater(.milliseconds(300)))
        XCTAssertEqual(transcript.apply(heard("", final: true), at: at(2)), .renewLater(.milliseconds(600)))
        XCTAssertEqual(transcript.apply(nothing, at: at(3)), .stop)
        // Spread over a long silence it is no fault.
        let patient = make()
        for second in [1.0, 20, 40, 60, 80] {
            XCTAssertEqual(patient.apply(nothing, at: at(second)), .renewLater(.milliseconds(300)))
        }
        // Dictation is switched off.
        XCTAssertEqual(make().apply(.failed(domain: "kLSRErrorDomain", code: 201), at: at(1)), .stop)
        // An error in the middle of a phrase may have lost words.
        let broken = make()
        _ = broken.apply(heard("open the"), at: at(1))
        XCTAssertEqual(broken.apply(.failed(domain: "example", code: 1), at: at(1.5)), .stop)
    }

    func testAnOldRequestIsReplacedOnlyInAPause() {
        let transcript = make()
        XCTAssertFalse(transcript.wantsRenewal(at: at(44)))
        XCTAssertTrue(transcript.wantsRenewal(at: at(45)))
        _ = transcript.apply(heard("open the"), at: at(46))
        XCTAssertFalse(transcript.wantsRenewal(at: at(47)))
        XCTAssertTrue(transcript.wantsRenewal(at: at(48)))
        _ = transcript.apply(heard("open the example", phraseEnd: true), at: at(50))
        XCTAssertTrue(transcript.wantsRenewal(at: at(50.1)))
        transcript.startAgain(at: at(50.1), lostSound: true)
        XCTAssertFalse(transcript.wantsRenewal(at: at(60)))
        XCTAssertEqual(events.last, .long(.soundLost))
    }

    func testOnlyACleanEndingIsFinal() async {
        func ending(_ before: [LongTranscript.Update], _ last: LongTranscript.Update?) async -> SpokenText {
            let transcript = make()
            for update in before { _ = transcript.apply(update, at: at(1)) }
            if let last { transcript.applyLast(last, at: at(2)) }
            return await transcript.result(timeout: .milliseconds(5))
        }
        let error = LongTranscript.Update.failed(domain: "kAFAssistantErrorDomain", code: 1110)
        let otherError = LongTranscript.Update.failed(domain: "example", code: 1110)
        var result = await ending([heard("open")], heard("open Mail", final: true))
        XCTAssertEqual(result, SpokenText(text: "open Mail", isFinal: true))
        // Nothing was being said.
        result = await ending([heard("open Mail", phraseEnd: true)], heard("", final: true))
        XCTAssertEqual(result, SpokenText(text: "open Mail", isFinal: true))
        result = await ending([heard("open Mail", phraseEnd: true)], error)
        XCTAssertTrue(result.isFinal)
        result = await ending([], error)
        XCTAssertEqual(result, SpokenText(text: "", isFinal: true))
        // Speech was late or broke down, so words may be missing whatever it had by then.
        for last in [otherError, nil] {
            result = await ending([heard("open Mail", phraseEnd: true)], last)
            XCTAssertEqual(result, SpokenText(text: "open Mail", isFinal: false))
            result = await ending([], last)
            XCTAssertEqual(result, SpokenText(text: "", isFinal: false))
        }
        // The end is missing.
        for last in [heard("", final: true), error, otherError, nil] {
            result = await ending([heard("delete the")], last)
            XCTAssertEqual(result, SpokenText(text: "delete the", isFinal: false))
        }
    }

    func testAnEndingAfterAPauseIsFinalWithoutASignFromSpeech() async {
        func ending(_ last: LongTranscript.Update?, after pause: Double, adding more: String? = nil) async -> Bool {
            let transcript = make()
            _ = transcript.apply(heard("open Mail"), at: at(1))
            transcript.soundEnded(at: at(1 + pause))
            if let more { transcript.applyLast(heard(more), at: at(1.1 + pause)) }
            if let last { transcript.applyLast(last, at: at(1.2 + pause)) }
            return await transcript.result(timeout: .milliseconds(5)).isFinal
        }
        var isLateFinal = await ending(nil, after: 2)
        XCTAssertFalse(isLateFinal)
        isLateFinal = await ending(.failed(domain: "example", code: 1), after: 2)
        XCTAssertFalse(isLateFinal)
        for last in [heard("", final: true), .failed(domain: "kAFAssistantErrorDomain", code: 1110)] {
            var isFinal = await ending(last, after: 2)
            XCTAssertTrue(isFinal)
            // Too soon to know.
            isFinal = await ending(last, after: 1.5)
            XCTAssertFalse(isFinal)
            // Speech was behind: there was more.
            isFinal = await ending(last, after: 2, adding: "open Mail and delete")
            XCTAssertFalse(isFinal)
        }
    }

    func testAFailureAlongTheWayLeavesADoubt() async {
        for (code, isFinal) in [(1110, true), (203, false)] {
            let transcript = make()
            _ = transcript.apply(.failed(domain: "kAFAssistantErrorDomain", code: code), at: at(5))
            transcript.startAgain(at: at(5.3))
            _ = transcript.apply(heard("open Mail"), at: at(6))
            transcript.applyLast(heard("open Mail", final: true), at: at(7))
            let result = await transcript.result(timeout: .seconds(5))
            XCTAssertEqual(result, SpokenText(text: "open Mail", isFinal: isFinal))
        }
    }

    func testNothingIsTakenInAfterTheEnd() async {
        let transcript = make()
        _ = transcript.apply(heard("open Mail"), at: at(1))
        transcript.end(isFinal: false)
        XCTAssertEqual(transcript.apply(heard("open Mail and more"), at: at(2)), .goOn)
        transcript.applyLast(heard("open Mail and more", final: true), at: at(2))
        transcript.startAgain(at: at(3))
        let result = await transcript.result(timeout: .seconds(5))
        XCTAssertEqual(result, SpokenText(text: "open Mail", isFinal: false))
        XCTAssertEqual(events.count, 1)
    }
}
