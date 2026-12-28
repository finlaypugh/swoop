import XCTest
@testable import SwoopInterface

final class StopListeningTests: XCTestCase {
    func testItCountsAloneAfterAConnectorOrAfterAPause() {
        for text in ["stop listening", "Stop listening.", "and stop listening please", "microphone off", "OK, stop listening"] {
            XCTAssertEqual(StopListening.read(text, settled: ""), .yes(rest: ""), text)
        }
        XCTAssertEqual(StopListening.read("open Chrome and stop listening", settled: ""), .yes(rest: "open Chrome"))
        XCTAssertEqual(StopListening.read("Open Chrome, and then microphone off", settled: ""), .yes(rest: "Open Chrome,"))
        XCTAssertEqual(
            StopListening.read("Open Chrome. Stop listening.", settled: "open chrome"), .yes(rest: "Open Chrome."))
    }

    func testItIsLeftAloneInsideASentence() {
        for text in [
            "", "stop", "listening", "stop listening to this song", "tell Sam to stop listening",
            "play the song stop listening", "open Chrome",
        ] {
            XCTAssertEqual(StopListening.read(text, settled: "open"), .no, text)
        }
    }

    func testWordsToWriteDownOrTakenBackAreNotSent() {
        for text in [
            "reply to Sam and say I am late and stop listening", "open Chrome no stop listening",
            "delete the draft actually stop listening",
        ] {
            XCTAssertEqual(StopListening.read(text, settled: ""), .unsure, text)
        }
        XCTAssertEqual(StopListening.read("write hello stop listening", settled: "write hello"), .unsure)
    }
}
