import XCTest
import SwoopShared
@testable import SwoopCore

final class SpokenOpensTests: XCTestCase {
    private func read(_ text: String) -> [String] {
        SpokenOpens.read(text).opens.map { $0.isComplete ? $0.name + "!" : $0.name }
    }

    func testANameIsCompleteOnlyWhenMoreFollows() {
        XCTAssertEqual(read("open Google"), ["Google"])
        XCTAssertEqual(read("open Google Chrome"), ["Google Chrome"])
        XCTAssertEqual(read("open Google Chrome and"), ["Google Chrome!"])
        XCTAssertEqual(read("please open Google Chrome then open YouTube"), ["Google Chrome!", "YouTube"])
        XCTAssertEqual(read("open Chrome open Gmail."), ["Chrome!", "Gmail!"])
        XCTAssertEqual(read("open"), [])
    }

    func testOnlyLeadingOpensCount() {
        XCTAssertEqual(read("type hello and open Chrome"), [])
        XCTAssertEqual(read("do not open Chrome"), [])
        XCTAssertEqual(read("quit Music and open Chrome"), [])
        XCTAssertEqual(read("open the settings menu"), [])
        let mixed = SpokenOpens.read("open Chrome and send the email and open Notes")
        XCTAssertEqual(mixed.opens.map(\.name), ["Chrome"])
        XCTAssertEqual(mixed.tail, "send the email and open Notes")
    }

    func testOnlyTheFixedWebsitesAreOpenedByAddress() {
        XCTAssertEqual(SpokenOpens.read("open you tube").opens.first?.action, .openSite(.youtube))
        XCTAssertEqual(SpokenOpens.read("open Example").opens.first?.action, .openApp(name: "Example"))
        XCTAssertEqual(SpokenOpens.read("open example.com").opens.first?.action, nil)
        XCTAssertTrue(Website.allCases.allSatisfy { $0.address.hasPrefix("https://") })
    }

    func testWhatWasOpenedIsLeftOut() {
        let done = SpokenOpens.read("open Chrome").opens
        XCTAssertEqual(SpokenOpens.read("open Chrome").rest(without: done), "")
        XCTAssertEqual(SpokenOpens.read("open Google Chrome.").rest(without: done), "")
        XCTAssertEqual(SpokenOpens.read("open Chrome and send the email").rest(without: done), "send the email")
        XCTAssertEqual(SpokenOpens.read("open Chrome and open YouTube").rest(without: done), "open YouTube")
        XCTAssertNil(SpokenOpens.read("open Notes").rest(without: done))
    }

    func testAChainIsNothingButOpens() {
        for text in ["open Chrome and Spotify", "open Chrome and open Spotify", "Open Chrome, Spotify.",
                     "please open Chrome then Spotify please", "open Chrome. Open Spotify."] {
            XCTAssertEqual(OpenChain.read(text)?.map(\.name), ["Chrome", "Spotify"], text)
        }
        XCTAssertEqual(OpenChain.read("open Chrome and YouTube")?.last?.action, .openSite(.youtube))
        for text in ["open Chrome", "open Chrome and", "open Chrome and scroll down", "open Chrome. Spotify",
                     "open Chrome and send the email", "open Chrome and quit Music", "Chrome and Spotify"] {
            XCTAssertNil(OpenChain.read(text), text)
        }
    }

    func testAChainMayUseOtherVerbs() {
        for text in ["switch to Mail and Notes", "go to Mail then bring up Notes", "open Mail, switch to Notes."] {
            XCTAssertEqual(OpenChain.read(text)?.map(\.name), ["Mail", "Notes"], text)
        }
        XCTAssertEqual(OpenChain.read("open Chrome and go to YouTube")?.last?.action, .openSite(.youtube))
        for text in ["switch to Mail", "open Chrome and go to the second email", "open Mail and go to settings",
                     "switch to Mail and YouTube", "open Chrome and go back", "open Chrome and open a new tab",
                     "go to Mail and", "switch to Sonnet and open Mail"] {
            XCTAssertNil(OpenChain.read(text), text)
        }
    }

    func testLooserVerbsStartWhileTheUserSpeaks() {
        let spoken = SpokenOpens.read("open Chrome, then switch to Mail, and go to YouTube")
        XCTAssertEqual(spoken.opens.map(\.name), ["Chrome", "Mail", "YouTube"])
        XCTAssertEqual(spoken.opens.map(\.verb), ["open", "switch to", "go to"])
        XCTAssertEqual(spoken.opens.map(\.isComplete), [true, true, false])
        XCTAssertEqual(spoken.tail, "")
        let rest = spoken.rest(without: Array(spoken.opens.prefix(1)))
        XCTAssertEqual(rest, "switch to Mail and go to YouTube")
    }

    func testEarlyReadingStopsAtTheFirstClauseItDoesNotUnderstand() {
        for text in ["go to the second email and open Mail", "switch to YouTube and open Mail",
                     "scroll down and open Mail", "go back and open Mail", "open a new tab and open Mail"] {
            XCTAssertEqual(SpokenOpens.read(text).opens, [], text)
        }
    }

    func testTheGoogleWebsiteDoesNotStandForGoogleChrome() {
        let done = SpokenOpens.read("open Google").opens
        XCTAssertNil(SpokenOpens.read("open Google Chrome").rest(without: done))
    }
}
