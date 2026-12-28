import SwoopShared
import XCTest
@testable import SwoopBrain

final class ModelRouterTests: XCTestCase {
    func testAutoStartsByDifficulty() {
        let cases: [(String, ModelTier)] = [
            ("click play", .haiku),
            ("open the plan document", .haiku),
            ("open Notes and click new", .haiku),
            ("open Notes then type hello", .sonnet),
            ("open Notes and click new and type hello", .sonnet),
            (Array(repeating: "word", count: 31).joined(separator: " "), .sonnet),
            ("open the research folder", .haiku),
            ("open Mail and research trains", .opus),
            ("help figure out this form", .opus),
            ("figure out why this will not print", .opus),
            ("compare these two tables", .opus),
        ]
        for (text, tier) in cases {
            var router = ModelRouter()
            XCTAssertEqual(router.startTask(text), TaskRoute(decision: .use(tier), text: text), text)
            XCTAssertEqual(router.currentTier, tier, text)
        }
    }

    func testTwoFailuresMoveUpButNeverToFable() {
        var router = ModelRouter()
        XCTAssertNil(router.currentTier)
        _ = router.startTask("click play")
        let decisions = (0..<8).map { _ in router.recordFailure() }
        XCTAssertEqual(decisions, [
            .use(.haiku), .use(.sonnet), .use(.sonnet), .use(.opus), .use(.opus), .use(.opus), .use(.opus), .use(.opus),
        ])
        XCTAssertEqual(router.startTask("click play").decision, .use(.haiku))
    }

    func testEscalateMovesUpOneTierUnlessPinned() {
        var router = ModelRouter()
        _ = router.startTask("click play")
        XCTAssertEqual(router.escalate(), .use(.sonnet))
        XCTAssertEqual(router.escalate(), .use(.opus))
        XCTAssertEqual(router.escalate(), .use(.opus))

        router = ModelRouter(choice: .fixed(.haiku))
        _ = router.startTask("figure out this")
        XCTAssertEqual(router.escalate(), .use(.haiku))
        XCTAssertEqual(router.recordFailure(), .use(.haiku))
        XCTAssertEqual(router.recordFailure(), .use(.haiku))
    }

    func testChoiceFromTheInterface() {
        var router = ModelRouter()
        router.setChoice(.fixed(.opus))
        XCTAssertEqual(router.startTask("click play").decision, .use(.opus))
        router.setChoice(.auto)
        XCTAssertEqual(router.startTask("click play").decision, .use(.haiku))
    }

    func testSpokenModelAppliesToOneTaskOrStandsWhenAlone() {
        var router = ModelRouter()
        XCTAssertEqual(router.startTask("Use opus to click play"), TaskRoute(decision: .use(.opus), text: "click play"))
        XCTAssertEqual(router.choice, .auto)
        XCTAssertEqual(router.startTask("click play").decision, .use(.haiku))
        XCTAssertEqual(router.startTask("use sonnet"), TaskRoute(decision: .choiceChanged(.fixed(.sonnet)), text: ""))
        XCTAssertEqual(router.choice, .fixed(.sonnet))
        XCTAssertEqual(router.startTask("click play").decision, .use(.sonnet))
        XCTAssertEqual(router.startTask("use auto").text, "")
        XCTAssertEqual(router.choice, .auto)
    }

    func testPhrases() {
        let cases: [(String, ModelTier, String)] = [
            ("use opus", .opus, ""),
            ("Please use Claude Opus.", .opus, ""),
            ("hey Swoop, use sonnet for this: open Mail", .sonnet, "open Mail"),
            ("use opus open Safari", .opus, "open Safari"),
            ("ask haiku to open Safari", .haiku, "open Safari"),
            ("switch to the sonnet model and open Mail", .sonnet, "open Mail"),
            ("open Safari, use opus", .opus, "open Safari"),
            ("open Safari and use fable please", .fable, "open Safari"),
            ("open Safari with the opus model.", .opus, "open Safari"),
            ("use opus for this document: fix typos", .opus, "for this document: fix typos"),
            ("use opus figure out why this fails", .opus, "figure out why this fails"),
            ("Swoop, use opus", .opus, ""),
            ("swoop use opus to open Mail", .opus, "open Mail"),
            ("use opus 4.5 to clean up", .opus, "clean up"),
            ("write a poem, use the haiku model", .haiku, "write a poem"),
            ("write a letter, use sonnet", .sonnet, "write a letter"),
        ]
        for (text, tier, remaining) in cases {
            let found = ModelPhrase.parse(text)
            XCTAssertEqual(found?.choice, .fixed(tier), text)
            XCTAssertEqual(found?.remaining, remaining, text)
        }
        XCTAssertEqual(ModelPhrase.parse("switch to automatic mode")?.choice, .auto)
    }

    func testOrdinaryRequestsNameNoModel() {
        for text in [
            "open the opus file", "search for a sonnet", "write a fable about a fox", "find a poem with sonnet in it",
            "use auto layout", "use opus's settings", "don't use opus", "how do I use haiku", "",
            "write a poem, use haiku", "use sonnet 18 in my essay", "use opus audio in the export",
        ] {
            XCTAssertNil(ModelPhrase.parse(text), text)
        }
    }

    func testFableNeedsConfirmationOnce() {
        var router = ModelRouter()
        XCTAssertEqual(
            router.startTask("use fable to click play"),
            TaskRoute(decision: .confirmFable, text: "click play")
        )
        XCTAssertNil(router.currentTier)
        XCTAssertEqual(router.decide(), .confirmFable)
        XCTAssertEqual(router.recordFailure(), .confirmFable)
        XCTAssertEqual(router.answerFable(approved: true), .use(.fable))
        XCTAssertEqual(router.currentTier, .fable)
        XCTAssertEqual(router.startTask("click play").decision, .use(.haiku))
        XCTAssertEqual(router.startTask("use fable to click play").decision, .use(.fable))
    }

    func testDecliningFableReturnsToAutoAndAsksAgainNextTime() {
        var router = ModelRouter(choice: .fixed(.fable))
        XCTAssertEqual(router.startTask("click play").decision, .confirmFable)
        XCTAssertEqual(router.answerFable(approved: false), .use(.haiku))
        XCTAssertEqual(router.choice, .auto)
        XCTAssertEqual(router.startTask("use fable to click play").decision, .confirmFable)
        XCTAssertEqual(router.answerFable(approved: false), .use(.haiku))
    }

    func testUnavailableModelsFallBackButNeverToFable() {
        var router = ModelRouter()
        _ = router.startTask("figure out this")
        XCTAssertEqual(router.markUnavailable(.opus), .use(.sonnet))
        XCTAssertEqual(router.currentTier, .sonnet)
        XCTAssertEqual(router.markUnavailable(.sonnet), .use(.haiku))
        XCTAssertEqual(router.markUnavailable(.haiku), .noneAvailable)
        XCTAssertNil(router.currentTier)

        router = ModelRouter()
        _ = router.startTask("click play")
        _ = router.markUnavailable(.sonnet)
        XCTAssertEqual(router.escalate(), .use(.opus))

        router = ModelRouter(choice: .fixed(.fable))
        _ = router.markUnavailable(.fable)
        XCTAssertEqual(router.startTask("click play").decision, .use(.opus))
    }

    func testFailuresAreCountedPerTierAndClearedBySuccess() {
        var router = ModelRouter()
        _ = router.startTask("click play")
        _ = router.recordFailure()
        router.recordSuccess()
        XCTAssertEqual(router.recordFailure(), .use(.haiku))
        XCTAssertEqual(router.escalate(), .use(.sonnet))
        XCTAssertEqual(router.recordFailure(), .use(.sonnet), "one failure on Sonnet is not two")
        XCTAssertEqual(router.recordFailure(), .use(.opus))
    }

    func testPinnedTierDoesNotChangeWhatAutoWouldUse() {
        var router = ModelRouter(choice: .fixed(.haiku))
        _ = router.startTask("figure out this")
        _ = router.escalate()
        router.setChoice(.auto)
        XCTAssertEqual(router.decide(), .use(.opus))
    }

    func testApprovalCountsOnlyWhileAskedAndCanBeWithdrawn() {
        var router = ModelRouter()
        _ = router.startTask("click play")
        XCTAssertEqual(router.answerFable(approved: true), .use(.haiku))
        XCTAssertNil(router.fableApproval)
        XCTAssertEqual(router.startTask("use fable to click play").decision, .confirmFable)
        _ = router.startTask("click play")
        _ = router.answerFable(approved: true)
        XCTAssertNil(router.fableApproval, "the question was no longer open")
        XCTAssertEqual(router.startTask("use fable to click play").decision, .confirmFable)
        _ = router.answerFable(approved: true)
        XCTAssertNotNil(router.fableApproval)
        router.withdrawFable()
        XCTAssertNil(router.fableApproval)
        XCTAssertEqual(router.startTask("use fable to click play").decision, .confirmFable)
    }

    func testModelNamedForThisHoldsForOneTask() {
        var router = ModelRouter()
        XCTAssertEqual(
            router.startTask("use opus for this"), TaskRoute(decision: .choiceChanged(.fixed(.opus)), text: "")
        )
        XCTAssertEqual(router.choice, .auto)
        XCTAssertEqual(router.startTask("click play").decision, .use(.opus))
        XCTAssertEqual(router.startTask("click play").decision, .use(.haiku))
    }

    func testReplacedPinnedTierIsReported() {
        var router = ModelRouter(choice: .fixed(.opus))
        _ = router.startTask("click play")
        XCTAssertNil(router.replacedTier)
        XCTAssertEqual(router.markUnavailable(.opus), .use(.sonnet))
        XCTAssertEqual(router.replacedTier, .opus)
        router.setChoice(.fixed(.opus))
        XCTAssertEqual(router.decide(), .use(.opus), "picking it again tries it again")
        XCTAssertNil(router.replacedTier)
    }

    func testAChangedTaskKeepsItsTierUnlessAModelIsNamed() {
        var router = ModelRouter()
        _ = router.startTask("start the music")
        _ = router.escalate()
        XCTAssertEqual(router.amendTask("no, the other one").decision, .use(.sonnet))
        XCTAssertEqual(router.amendTask("no, use opus for this").decision, .use(.opus))
    }
}
