import XCTest
import SwoopShared
@testable import SwoopCore

final class StepGateTests: XCTestCase {
    private let wait = Action.wait(seconds: 0)

    // MARK: Step limit

    func testRule_stepLimit_isBlockedOrAsks() {
        var gate = StepGate()
        for step in 1...TaskLimits.maxSteps {
            // Model commands and instant actions share one count.
            let decision = step.isMultiple(of: 2)
                ? gate.check(.action(wait, riskHint: nil), snapshot: Fixtures.screen(), image: nil)
                : gate.check(wait, snapshot: Fixtures.screen(), image: nil)
            XCTAssertEqual(decision, .run(.wait(seconds: 0)))
        }
        XCTAssertEqual(gate.budget.remaining, 0)
        XCTAssertEqual(gate.check(wait, snapshot: Fixtures.screen(), image: nil), .budgetExhausted)
        XCTAssertEqual(gate.lastRule, .stepLimit)
        XCTAssertEqual(gate.check(wait, snapshot: Fixtures.screen(), image: nil), .budgetExhausted)
    }

    func testRule_stepLimit_harmlessActionPasses() {
        var gate = StepGate(budget: TaskBudget(limit: 1))
        XCTAssertEqual(gate.check(.say("hi"), snapshot: Fixtures.screen(), image: nil), .notAnAction(.say("hi")))
        XCTAssertEqual(gate.check(wait, snapshot: Fixtures.screen(), image: nil), .run(.wait(seconds: 0)))
    }

    func testLimitCannotBeRaised() {
        XCTAssertEqual(TaskBudget(limit: 1_000).limit, TaskLimits.maxSteps)
        XCTAssertEqual(TaskBudget(limit: -5).remaining, 0)
    }

    func testRefusedStepsCount() {
        var gate = StepGate(budget: TaskBudget(limit: 1))
        guard case .refused = gate.check(.click(target: .element(id: 5), button: .left, count: 1), snapshot: Fixtures.screen(), image: nil) else {
            return XCTFail("should be refused")
        }
        XCTAssertEqual(gate.check(wait, snapshot: Fixtures.screen(), image: nil), .budgetExhausted)
    }

    func testInvalidActionsAreRefused() {
        let bad: [Action] = [
            .click(target: .element(id: 1), button: .left, count: 0), .click(target: .element(id: -1), button: .left, count: 1),
            .click(target: .imagePoint(x: .nan, y: 0), button: .left, count: 1), .type(text: ""), .type(text: "\u{1B}"),
            .key(KeyStroke(key: "nope")), .scroll(direction: .up, amount: 0, target: nil),
            .scroll(direction: .up, amount: 1, target: .element(id: -1)), .openApp(name: "a/b"), .quitApp(name: ""),
            .wait(seconds: .infinity),
        ]
        for action in bad { assertRefused(action, screen(label: "Play"), .brokenReply, "\(action)") }
    }

    func testRunHoldsTheOneSpellingOfAKey() {
        XCTAssertEqual(gate(.key(KeyStroke(key: "Enter")), Fixtures.writing).decision, .run(.key(KeyStroke(key: "return"))))
    }

    // MARK: Confirming

    private func ask(_ action: Action, _ snapshot: ScreenSnapshot) -> (gate: StepGate, id: UUID)? {
        var gate = StepGate()
        guard case let .needsConfirmation(request, _) = gate.check(action, snapshot: snapshot, image: Fixtures.image()) else {
            XCTFail("should ask")
            return nil
        }
        return (gate, request.id)
    }

    private func answer(_ action: Action, asked: ScreenSnapshot, now: ScreenSnapshot, approved: Bool = true) -> StepDecision? {
        guard let question = ask(action, asked) else { return nil }
        var gate = question.gate
        let id = question.id
        let decision = gate.confirm(id, approved: approved, snapshot: now)
        guard case .refused = gate.confirm(id, approved: true, snapshot: asked) else {
            XCTFail("a question must work only once")
            return nil
        }
        return decision
    }

    private func assertRefuses(_ decision: StepDecision?, _ note: String = "", file: StaticString = #filePath, line: UInt = #line) {
        guard case .refused? = decision else { return XCTFail("\(note): \(String(describing: decision))", file: file, line: line) }
    }

    func testYesRunsWhenNothingChanged() {
        let snapshot = screen(label: "Send")
        let expected = StepDecision.run(.click(at: ScreenPoint(x: 140, y: 110), button: .left, count: 1))
        XCTAssertEqual(answer(clickOne(), asked: snapshot, now: snapshot), expected)
        // The same button under another number.
        XCTAssertEqual(answer(clickOne(), asked: snapshot, now: Fixtures.screen(Fixtures.browser, [Fixtures.element(8, "AXButton", "Send")])), expected)
        XCTAssertEqual(answer(.quitApp(name: "Notes"), asked: Fixtures.writing, now: Fixtures.writing), .run(.quitApp(name: "Notes")))
        let point = Action.click(target: .imagePoint(x: 70, y: 55), button: .left, count: 1)
        XCTAssertEqual(answer(point, asked: snapshot, now: snapshot), expected)
    }

    func testNoAndUnknownQuestionsNeverRun() {
        let snapshot = screen(label: "Send")
        assertRefuses(answer(clickOne(), asked: snapshot, now: snapshot, approved: false))
        var gate = StepGate()
        assertRefuses(gate.confirm(UUID(), approved: true, snapshot: snapshot))
    }

    func testANewerStepCancelsTheQuestion() {
        let snapshot = screen(label: "Send")
        guard let question = ask(clickOne(), snapshot) else { return }
        var gate = question.gate
        _ = gate.check(wait, snapshot: snapshot, image: nil)
        assertRefuses(gate.confirm(question.id, approved: true, snapshot: snapshot))
        var second = question.gate
        _ = second.check(.look, snapshot: snapshot, image: nil)
        assertRefuses(second.confirm(question.id, approved: true, snapshot: snapshot))
    }

    func testChangesAfterTheQuestionStopTheClick() {
        let asked = screen(label: "Send")
        var renamedApp = asked
        renamedApp.app = Fixtures.mail
        var blind = asked
        blind.isAccessibilityAvailable = false
        let changes: [(String, ScreenSnapshot)] = [
            ("other app", renamedApp), ("no access", blind), ("other label", screen(label: "Send all")), ("gone", screen(label: "Play")),
            ("moved", Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", "Send", x: 300)])),
            ("off", Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", "Send", enabled: false)])),
            ("covered", Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", "Send"), Fixtures.element(2, "AXButton", "Pay", width: 70)])),
            ("doubled", Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", "Send"), Fixtures.element(1, "AXButton", "Send")])),
        ]
        for (note, now) in changes { assertRefuses(answer(clickOne(), asked: asked, now: now), note) }
    }

    func testChangesAfterTheQuestionStopKeys() {
        let field = Fixtures.element(2, "AXTextField", "City", value: "a")
        let asked = Fixtures.screen(Fixtures.browser, [field], focus: field)
        let enter = key("return")
        XCTAssertEqual(answer(enter, asked: asked, now: asked), .run(.key(KeyStroke(key: "return"))))
        var edited = asked
        edited.focused?.value = "ab"
        XCTAssertEqual(answer(enter, asked: asked, now: edited), .run(.key(KeyStroke(key: "return"))))

        var moved = asked
        moved.focused = Fixtures.element(3, "AXTextField", "Amount", y: 200)
        assertRefuses(answer(enter, asked: asked, now: moved), "other field")
        var unfocused = asked
        unfocused.focused = nil
        assertRefuses(answer(enter, asked: asked, now: unfocused), "no focus")
        var titled = asked
        titled.windowTitle = "Something else"
        assertRefuses(answer(enter, asked: asked, now: titled), "other window")
        var secure = asked
        secure.isSecureInputActive = true
        assertRefuses(answer(enter, asked: asked, now: secure), "a new kind of risk")
        assertRefuses(answer(.type(text: "a\nb"), asked: asked, now: secure), "typing is now blocked")
        assertRefuses(answer(enter, asked: Fixtures.screen(nil), now: Fixtures.screen(nil)), "app never known")
    }

    // MARK: Wording

    func testQuestionsSayWhatWillHappen() {
        let expected: [(String, String)] = [("Send", "Send"), ("Delete", "Delete"), ("Buy", "Pay"), ("Quit", "Quit"), ("Submit", "Continue")]
        for (label, button) in expected {
            guard case let .needsConfirmation(request, _) = gate(clickOne(), screen(label: label)).decision else { return XCTFail(label) }
            XCTAssertEqual(request.title, "Click \u{201C}\(label)\u{201D}?")
            XCTAssertEqual(request.confirmLabel, button)
            XCTAssertFalse(request.detail.isEmpty)
        }
        let field = Fixtures.element(2, "AXTextField", "City")
        let typed = gate(.type(text: "a\nb"), Fixtures.screen(Fixtures.browser, [field], focus: field)).decision
        guard case let .needsConfirmation(request, _) = typed else { return XCTFail("should ask") }
        XCTAssertTrue(request.detail.contains("line breaks"))
    }

    func testDescriptions() {
        let snapshot = Fixtures.screen(Fixtures.editor, [
            Fixtures.element(1, "AXButton", "Play\n\u{202E}it"), Fixtures.element(2, "AXButton", ""),
            Fixtures.element(3, "AXButton", String(repeating: "b", count: 90)),
        ])
        func click(_ id: Int, _ button: MouseButton = .left, _ count: Int = 1) -> Action {
            .click(target: .element(id: id), button: button, count: count)
        }
        let expected: [(Action, String)] = [
            (click(1), "Click \u{201C}Play it\u{201D}"),
            (click(2, .right), "Right-click an item with no label"),
            (click(3, .left, 2), "Double-click \u{201C}\(String(repeating: "b", count: 40))\u{2026}\u{201D}"),
            (.click(target: .imagePoint(x: 1, y: 1), button: .left, count: 1), "Click a spot on the screen"),
            (.type(text: "hello"), "Type \u{201C}hello\u{201D}"),
            (.type(text: String(repeating: "a", count: 500)), "Type \u{201C}\(String(repeating: "a", count: 30))\u{2026}\u{201D} (500 characters)"),
            (.key(KeyStroke(key: "s", modifiers: [.command, .shift])), "Press \u{21E7}\u{2318}S"),
            (.key(KeyStroke(key: "pagedown")), "Press Page Down"), (.key(KeyStroke(key: "return")), "Press Return"),
            (.scroll(direction: .down, amount: 3, target: nil), "Scroll down"),
            (.openApp(name: "Notes"), "Open Notes"), (.quitApp(name: "Notes"), "Quit Notes"),
            (.wait(seconds: 1), "Wait 1 second"), (.wait(seconds: 0.5), "Wait 0.5 seconds"),
        ]
        for (action, text) in expected { XCTAssertEqual(ActionDescriber.describe(action, snapshot: snapshot), text) }
        let secret = Fixtures.element(1, "AXTextField", "", secure: true)
        XCTAssertEqual(ActionDescriber.describe(.type(text: "abc"), snapshot: Fixtures.screen(Fixtures.browser, [secret], focus: secret)),
                       "Type 3 hidden characters")
    }
}
