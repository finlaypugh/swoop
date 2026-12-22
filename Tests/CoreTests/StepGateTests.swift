import XCTest
import SwoopShared
@testable import SwoopCore

final class StepGateTests: XCTestCase {
    private let wait = Action.wait(seconds: 0)

    // MARK: Step limit

    func testRule_stepLimit_isBlockedOrAsks() {
        let gate = StepGate()
        for step in 1...TaskLimits.maxSteps {
            // Model commands and instant actions share one count.
            let decision = step.isMultiple(of: 2)
                ? gate.check(.action(wait, riskHint: nil), seen: Fixtures.screen(), image: nil, now: Fixtures.screen())
                : gate.check(instant: wait, now: Fixtures.screen())
            XCTAssertEqual(decision, .run(.wait(seconds: 0)))
        }
        XCTAssertEqual(gate.budget.remaining, 0)
        XCTAssertEqual(gate.check(instant: wait, now: Fixtures.screen()), .budgetExhausted)
        XCTAssertEqual(gate.lastRule, .stepLimit)
        XCTAssertEqual(gate.check(instant: wait, now: Fixtures.screen()), .budgetExhausted)
    }

    func testRule_stepLimit_harmlessActionPasses() {
        let gate = StepGate(budget: TaskBudget(limit: 1))
        XCTAssertEqual(gate.check(.say("hi"), seen: Fixtures.screen(), image: nil, now: Fixtures.screen()), .notAnAction(.say("hi")))
        XCTAssertEqual(gate.check(instant: wait, now: Fixtures.screen()), .run(.wait(seconds: 0)))
    }

    func testLimitCannotBeRaised() {
        XCTAssertEqual(TaskBudget(limit: 1_000).limit, TaskLimits.maxSteps)
        XCTAssertEqual(TaskBudget(limit: -5).remaining, 0)
    }

    func testRefusedStepsCount() {
        let gate = StepGate(budget: TaskBudget(limit: 1))
        guard case .refused = gate.check(instant: .openApp(name: "a/b"), now: Fixtures.screen()) else {
            return XCTFail("should be refused")
        }
        XCTAssertEqual(gate.check(instant: wait, now: Fixtures.screen()), .budgetExhausted)
    }

    func testInvalidActionsAreRefused() {
        let bad: [Action] = [
            .click(target: .element(id: 1), button: .left, count: 0), .click(target: .element(id: -1), button: .left, count: 1),
            .click(target: .imagePoint(x: .nan, y: 0, label: "a"), button: .left, count: 1), .type(text: ""), .type(text: "\u{1B}"),
            .key(KeyStroke(key: "nope")), .scroll(direction: .up, amount: 0, target: nil),
            .scroll(direction: .up, amount: 1, target: .element(id: -1)), .openApp(name: "a/b"), .quitApp(name: ""),
            .wait(seconds: .infinity),
        ]
        for action in bad { assertRefused(action, screen(label: "Play"), .brokenReply, "\(action)") }
    }

    func testRunHoldsTheOneSpellingOfAKey() {
        XCTAssertEqual(gate(.key(KeyStroke(key: "Enter")), Fixtures.writing).decision, .run(.key(KeyStroke(key: "return"))))
    }

    // MARK: The screen the model saw

    func testElementNumbersBelongToTheScreenTheModelSaw() {
        let play = Fixtures.element(1, "AXButton", "Play")
        let seen = Fixtures.screen(Fixtures.browser, [play])
        func decide(_ action: Action, _ now: ScreenSnapshot) -> StepDecision {
            let gate = StepGate()
            return gate.check(.action(action, riskHint: nil), seen: seen, image: Fixtures.image(), now: now)
        }
        let point = Action.click(target: .imagePoint(x: 70, y: 55, label: "Play"), button: .left, count: 1)
        let scroll = Action.scroll(direction: .down, amount: 1, target: .element(id: 1))
        let expected = StepDecision.run(.click(at: ScreenPoint(x: 140, y: 110), button: .left, count: 1))

        // Same button, new number, while the old number now belongs to something else.
        let renumbered = Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", "Settings", y: 500), Fixtures.element(2, "AXButton", "Play")])
        XCTAssertEqual(decide(clickOne(), renumbered), expected)
        XCTAssertEqual(decide(point, renumbered), expected)
        XCTAssertEqual(decide(scroll, renumbered), .run(.scroll(direction: .down, amount: 1, at: ScreenPoint(x: 140, y: 110))))

        let replaced = Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", "Settings")])
        let covered = Fixtures.screen(Fixtures.browser, [play, Fixtures.element(2, "AXButton", "Settings", width: 70)])
        for now in [replaced, covered, Fixtures.screen(Fixtures.browser), Fixtures.screen(Fixtures.mail, [play])] {
            for action in [clickOne(), point, scroll] { assertRefuses(decide(action, now), "\(action)") }
        }
    }

    func testInstantCommandsCannotNameAPlace() {
        let gate = StepGate()
        assertRefuses(gate.check(instant: clickOne(), now: screen(label: "Play")))
        XCTAssertEqual(gate.lastRule, .brokenReply)
    }

    // MARK: Confirming

    private func ask(_ action: Action, _ snapshot: ScreenSnapshot) -> (gate: StepGate, id: UUID)? {
        let gate = StepGate()
        guard case let .needsConfirmation(request, _) = gate.check(.action(action, riskHint: nil), seen: snapshot, image: Fixtures.image(), now: snapshot) else {
            XCTFail("should ask")
            return nil
        }
        return (gate, request.id)
    }

    private func answer(_ action: Action, asked: ScreenSnapshot, now: ScreenSnapshot, approved: Bool = true) -> StepDecision? {
        guard let question = ask(action, asked) else { return nil }
        let gate = question.gate
        let id = question.id
        let decision = gate.confirm(id, approved: approved, now: now)
        guard case .refused = gate.confirm(id, approved: true, now: asked) else {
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
        let point = Action.click(target: .imagePoint(x: 70, y: 55, label: "Send"), button: .left, count: 1)
        XCTAssertEqual(answer(point, asked: snapshot, now: snapshot), expected)
    }

    func testNoAndUnknownQuestionsNeverRun() {
        let snapshot = screen(label: "Send")
        assertRefuses(answer(clickOne(), asked: snapshot, now: snapshot, approved: false))
        let gate = StepGate()
        assertRefuses(gate.confirm(UUID(), approved: true, now: snapshot))
    }

    func testANewerStepCancelsTheQuestion() {
        let snapshot = screen(label: "Send")
        guard let question = ask(clickOne(), snapshot) else { return }
        let gate = question.gate
        _ = gate.check(instant: wait, now: snapshot)
        assertRefuses(gate.confirm(question.id, approved: true, now: snapshot))
        let second = StepGate()
        guard case let .needsConfirmation(asked, _) = second.check(.action(clickOne(), riskHint: nil), seen: snapshot, image: nil, now: snapshot) else {
            return XCTFail("should ask")
        }
        _ = second.check(.look, seen: snapshot, image: nil, now: snapshot)
        assertRefuses(second.confirm(asked.id, approved: true, now: snapshot))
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
        edited.focused = Fixtures.element(2, "AXTextField", "City", value: "ab")
        assertRefuses(answer(enter, asked: asked, now: edited), "what would be sent has changed")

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
        assertRefuses(answer(.type(text: "a\n"), asked: asked, now: secure), "typing is now blocked")
        assertRefused(enter, Fixtures.screen(nil))
    }

    func testSafetyIsJudgedOnTheScreenAsItIsNow() {
        let field = Fixtures.element(2, "AXTextField", "City")
        let secret = Fixtures.element(2, "AXTextField", "City", secure: true)
        let seen = Fixtures.screen(Fixtures.browser, [field], focus: field)
        let gate = StepGate()
        assertRefuses(gate.check(.action(.type(text: "x"), riskHint: nil), seen: seen, image: nil,
                                 now: Fixtures.screen(Fixtures.browser, [secret], focus: secret)))
        XCTAssertEqual(gate.lastRule, .passwordField)
        // And a risk that is gone does not matter any more.
        XCTAssertEqual(gate.check(.action(.type(text: "x"), riskHint: nil), seen: Fixtures.screen(Fixtures.browser, [secret], focus: secret),
                                  image: nil, now: seen), .run(.type(text: "x")))
        let more = Fixtures.element(3, "AXStaticText", "Send", x: 102, y: 102, width: 10, height: 10)
        let play = Fixtures.element(1)
        assertRefuses(gate.check(.action(clickOne(), riskHint: nil), seen: Fixtures.screen(Fixtures.browser, [play]), image: nil,
                                 now: Fixtures.screen(Fixtures.browser, [play, more])))
    }

    func testTypingStaysInTheAppTheModelSaw() {
        let seen = Fixtures.screen(Fixtures.browser)
        let text = ModelCommand.action(.type(text: "x"), riskHint: nil)
        let gate = StepGate()
        assertRefuses(gate.check(text, seen: seen, image: nil, now: Fixtures.writing))
        // This reply opened the other app itself.
        _ = gate.check(.action(.openApp(name: "TextEdit"), riskHint: nil), seen: seen, image: nil, now: seen)
        XCTAssertEqual(gate.check(text, seen: seen, image: nil, now: Fixtures.writing), .run(.type(text: "x")))
        // The next reply did not.
        XCTAssertEqual(gate.check(.look, seen: seen, image: nil, now: seen), .notAnAction(.look))
        assertRefuses(gate.check(text, seen: seen, image: nil, now: Fixtures.writing))
    }

    func testAnAnswerFitsOnlyItsOwnQuestion() {
        let snapshot = screen(label: "Send")
        let gate = StepGate()
        func question() -> UUID? {
            guard case let .needsConfirmation(request, marker) = gate.check(.action(clickOne(), riskHint: nil), seen: snapshot, image: nil, now: snapshot)
            else { return nil }
            XCTAssertEqual(marker, StepMarker(point: ScreenPoint(x: 140, y: 110), label: "Click \u{201C}Send\u{201D}"))
            return request.id
        }
        guard let first = question(), let second = question() else { return XCTFail("should ask") }
        assertRefuses(gate.confirm(first, approved: true, now: snapshot))
        guard case .run = gate.confirm(second, approved: true, now: snapshot) else { return XCTFail("the open question still works") }
    }

    func testAQuestionFromAHintAndOnTheLastStep() {
        let snapshot = screen(label: "Play")
        let gate = StepGate(budget: TaskBudget(limit: 1))
        guard case let .needsConfirmation(request, _) = gate.check(.action(clickOne(), riskHint: .pay), seen: snapshot, image: nil, now: snapshot)
        else { return XCTFail("should ask") }
        XCTAssertEqual(gate.budget.remaining, 0)
        XCTAssertEqual(gate.confirm(request.id, approved: true, now: snapshot), .run(.click(at: ScreenPoint(x: 140, y: 110), button: .left, count: 1)))
    }

    func testQuestionsExpire() {
        let snapshot = screen(label: "Send")
        var time = ContinuousClock.now
        let gate = StepGate(clock: { time })
        for (seconds, runs) in [(180, true), (181, false)] {
            guard case let .needsConfirmation(request, _) = gate.check(.action(clickOne(), riskHint: nil), seen: snapshot, image: nil, now: snapshot)
            else { return XCTFail("should ask") }
            time = time.advanced(by: .seconds(seconds))
            let decision = gate.confirm(request.id, approved: true, now: snapshot)
            if runs {
                guard case .run = decision else { return XCTFail("\(decision)") }
            } else {
                assertRefuses(decision)
            }
        }
    }

    func testMoreChangesAfterTheQuestion() {
        let asked = screen(label: "Send")
        var titled = asked
        titled.windowTitle = "Another window"
        assertRefuses(answer(clickOne(), asked: asked, now: titled), "other window")
        func mail(_ body: String) -> ScreenSnapshot {
            Fixtures.screen(Fixtures.mail, [Fixtures.element(1, "AXButton", "Send"), Fixtures.element(2, "AXTextArea", "Body", value: body, y: 300)])
        }
        assertRefuses(answer(clickOne(), asked: mail("a"), now: mail("b")), "other text")
        var partial = asked
        partial.isComplete = false
        assertRefuses(answer(clickOne(), asked: asked, now: partial), "a new worry")
        // Quitting an app by name does not depend on what is in front.
        XCTAssertEqual(answer(.quitApp(name: "Notes"), asked: Fixtures.writing, now: asked), .run(.quitApp(name: "Notes")))
    }

    // MARK: Findings of the second review

    func testTheAmountsAndChoicesMustStayTheSame() {
        func shop(_ button: String, _ others: UIElement...) -> ScreenSnapshot {
            Fixtures.screen(Fixtures.browser, [Fixtures.element(1, "AXButton", button)] + others)
        }
        func text(_ label: String, _ role: String = "AXStaticText", value: String? = nil) -> UIElement {
            Fixtures.element(2, role, label, value: value, y: 300)
        }
        func isRefused(_ asked: ScreenSnapshot, _ now: ScreenSnapshot) -> Bool {
            if case .refused? = answer(clickOne(), asked: asked, now: now) { return true }
            return false
        }
        XCTAssertTrue(isRefused(shop("Pay", text("Total $5")), shop("Pay", text("Total $500"))))
        XCTAssertTrue(isRefused(shop("Pay", text("Total 5 kr")), shop("Pay", text("Total 500 kr"))))
        XCTAssertTrue(isRefused(shop("Pay", text("Total $5")), shop("Pay")))
        for button in ["Pay", "Send"] {
            XCTAssertTrue(isRefused(shop(button, text("Gift", "AXCheckBox", value: "0")), shop(button, text("Gift", "AXCheckBox", value: "1"))))
            XCTAssertTrue(isRefused(shop(button, text("Alex Example", "AXHeading")), shop(button, text("Sam Example", "AXHeading"))))
            // A clock may move on, and other words may change.
            XCTAssertFalse(isRefused(shop(button, text("12:31")), shop(button, text("12:32"))))
            XCTAssertFalse(isRefused(shop(button, text("Hello")), shop(button, text("Goodbye"))))
        }
        XCTAssertFalse(isRefused(shop("Send", text("3 online")), shop("Send", text("4 online"))))
    }

    func testOnlyTheAppThatWasOpenedMayGetTheTyping() {
        let seen = Fixtures.screen(Fixtures.browser, [Fixtures.element(1)])
        let text = ModelCommand.action(.type(text: "x"), riskHint: nil)
        func gateAfter(_ action: Action) -> StepGate {
            let gate = StepGate()
            guard case .run = gate.check(.action(action, riskHint: nil), seen: seen, image: nil, now: seen) else {
                XCTFail("\(action)")
                return gate
            }
            return gate
        }
        func isTyped(_ gate: StepGate, _ now: ScreenSnapshot) -> Bool {
            gate.check(text, seen: seen, image: nil, now: now) == .run(.type(text: "x"))
        }
        func writing(in name: String, _ id: String = "com.apple.TextEdit") -> ScreenSnapshot {
            Fixtures.screen(AppInfo(bundleID: id, name: name), [Fixtures.textArea], focus: Fixtures.textArea)
        }
        for name in ["TextEdit", "textedit", "Text Edit", "TextEdit.app", "com.apple.TextEdit"] {
            XCTAssertTrue(isTyped(gateAfter(.openApp(name: name)), Fixtures.writing), name)
        }
        XCTAssertTrue(isTyped(gateAfter(.openApp(name: "Editor")), writing(in: "Example Editor")))
        XCTAssertFalse(isTyped(gateAfter(.openApp(name: "Notes")), Fixtures.writing), "not the one that was opened")
        XCTAssertFalse(isTyped(gateAfter(.openApp(name: "TextEdit")), writing(in: "Safari", "com.apple.Safari")), "not in front yet")
        // A click or a shortcut is no promise about what comes to the front.
        XCTAssertFalse(isTyped(gateAfter(clickOne()), Fixtures.writing))
        XCTAssertFalse(isTyped(gateAfter(key("cmd+tab")), Fixtures.writing))
        // The screen looks the same to the next reply, which did not open anything.
        let gate = gateAfter(.openApp(name: "TextEdit"))
        gate.beginReply()
        XCTAssertFalse(isTyped(gate, Fixtures.writing))
        // It also closes an open question.
        let send = screen(label: "Send")
        guard let question = ask(clickOne(), send) else { return }
        question.gate.beginReply()
        assertRefuses(question.gate.confirm(question.id, approved: true, now: send))
    }

    func testBlindQuestionsExpireSoon() {
        func decide(after seconds: Int, title: String?, isBlind: Bool = true) -> StepDecision? {
            var snapshot = screen(label: "Play")
            snapshot.isAccessibilityAvailable = !isBlind
            snapshot.windowTitle = title
            var time = ContinuousClock.now
            let gate = StepGate(clock: { time })
            let point = Action.click(target: .imagePoint(x: 70, y: 55, label: "Send"), button: .left, count: 1)
            guard case let .needsConfirmation(request, _) = gate.check(.action(point, riskHint: nil), seen: snapshot, image: Fixtures.image(), now: snapshot)
            else { return nil }
            time = time.advanced(by: .seconds(seconds))
            return gate.confirm(request.id, approved: true, now: snapshot)
        }
        let runs = StepDecision.run(.click(at: ScreenPoint(x: 140, y: 110), button: .left, count: 1))
        XCTAssertEqual(decide(after: 10, title: nil), runs)
        assertRefuses(decide(after: 11, title: nil))
        assertRefuses(decide(after: 11, title: " "))
        XCTAssertEqual(decide(after: 11, title: "Example"), runs)
        XCTAssertEqual(decide(after: 11, title: nil, isBlind: false), runs)
    }

    func testTheQuestionNamesWhatIsPressed() {
        let row = Fixtures.element(1, "AXRow", "Holiday photos", x: 0, width: 280)
        let covered = Fixtures.screen(Fixtures.browser, [row, Fixtures.element(2, "AXButton", "Delete")])
        guard case let .needsConfirmation(click, _) = gate(clickOne(), covered).decision else { return XCTFail("should ask") }
        XCTAssertEqual(click.title, "Click \u{201C}Delete\u{201D} on \u{201C}Holiday photos\u{201D}?")
        let button = Fixtures.element(2, "AXButton", "Submit")
        let focused = Fixtures.screen(Fixtures.browser, [button], focus: button)
        guard case let .needsConfirmation(space, _) = gate(key("space"), focused).decision else { return XCTFail("should ask") }
        XCTAssertEqual(space.title, "Press Space on \u{201C}Submit\u{201D}?")
        // What is on the button must also stay the same.
        var changed = focused
        changed.elements.append(Fixtures.element(3, "AXStaticText", "Twice", x: 102, y: 102, width: 10, height: 10))
        assertRefuses(answer(key("space"), asked: focused, now: changed))
    }

    func testLookingAndTalkingAreLimitedToo() {
        let gate = StepGate(budget: TaskBudget(limit: 2))
        let snapshot = Fixtures.screen()
        XCTAssertEqual(gate.check(.look, seen: snapshot, image: nil, now: snapshot), .notAnAction(.look))
        XCTAssertEqual(gate.check(.say("a"), seen: snapshot, image: nil, now: snapshot), .notAnAction(.say("a")))
        XCTAssertEqual(gate.check(.look, seen: snapshot, image: nil, now: snapshot), .budgetExhausted)
        XCTAssertEqual(gate.lastRule, .stepLimit)
        XCTAssertEqual(gate.check(.done(nil), seen: snapshot, image: nil, now: snapshot), .notAnAction(.done(nil)))
    }

    func testRulesAreClearedWhenNoneIsInvolved() {
        let gate = StepGate()
        let snapshot = screen(label: "Send")
        guard case let .needsConfirmation(request, _) = gate.check(.action(clickOne(), riskHint: nil), seen: snapshot, image: nil, now: snapshot)
        else { return XCTFail("should ask") }
        XCTAssertEqual(gate.lastRules, [.sending])
        assertRefuses(gate.confirm(request.id, approved: false, now: snapshot))
        XCTAssertNil(gate.lastRule)
        assertRefuses(gate.check(.action(.click(target: .element(id: 9), button: .left, count: 1), riskHint: nil), seen: snapshot, image: nil, now: snapshot))
        XCTAssertNil(gate.lastRule)
    }

    // MARK: Wording

    func testTheUserSeesAllOfWhatTheyApprove() {
        let long = String(repeating: "word ", count: 200) + "end"
        guard case let .needsConfirmation(typed, marker) = gate(.type(text: long), Fixtures.writing, hint: .send).decision else { return XCTFail("should ask") }
        XCTAssertTrue(typed.detail.contains(long))
        XCTAssertNil(marker)
        let point = Action.click(target: .imagePoint(x: 70, y: 55, label: "Play"), button: .left, count: 1)
        guard case let .needsConfirmation(click, _) = gate(point, screen(label: "Pay"), image: Fixtures.image()).decision else { return XCTFail("should ask") }
        XCTAssertEqual(click.title, "Click \u{201C}Pay\u{201D} (the model calls it \u{201C}Play\u{201D})?")
        for text in ["a\u{2800}b", "a\u{200C}b"] {
            guard case let .needsConfirmation(hidden, _) = gate(.type(text: text), Fixtures.writing, hint: .send).decision else { return XCTFail("should ask") }
            XCTAssertTrue(hidden.detail.contains("cannot be seen"))
        }
        // Typing would fail on these, so there is nothing to ask.
        for text in ["a\u{200B}b", "a\u{3164}b", "a\u{2060}b", "a\u{E0041}b", "a\u{2028}", "a\u{E000}", "a" + String(repeating: "\u{0301}", count: 30)] {
            assertRefused(.type(text: text), Fixtures.writing, .brokenReply, text)
        }
        assertRuns(.type(text: "\u{1F469}\u{200D}\u{1F52C} \u{2764}\u{FE0F} \u{D55C}\u{AE00}\n"), Fixtures.writing)
    }

    func testQuestionsSayWhatWillHappen() {
        let expected: [(String, String)] = [("Send", "Send"), ("Delete", "Delete"), ("Buy", "Pay"), ("Quit", "Quit"), ("Submit", "Continue")]
        for (label, button) in expected {
            guard case let .needsConfirmation(request, _) = gate(clickOne(), screen(label: label)).decision else { return XCTFail(label) }
            XCTAssertEqual(request.title, "Click \u{201C}\(label)\u{201D}?")
            XCTAssertEqual(request.confirmLabel, button)
            XCTAssertFalse(request.detail.isEmpty)
        }
        let field = Fixtures.element(2, "AXTextField", "City")
        let typed = gate(.type(text: "a\n"), Fixtures.screen(Fixtures.browser, [field], focus: field)).decision
        guard case let .needsConfirmation(request, _) = typed else { return XCTFail("should ask") }
        XCTAssertTrue(request.detail.contains("line break"))
        let tabbed = gate(.type(text: "a\t"), Fixtures.screen(Fixtures.browser, [field], focus: field), hint: .send).decision
        guard case let .needsConfirmation(tabRequest, _) = tabbed else { return XCTFail("should ask") }
        XCTAssertTrue(tabRequest.detail.contains("another box"))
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
            (.click(target: .imagePoint(x: 1, y: 1, label: "Play"), button: .left, count: 1),
             "Click the spot the model calls \u{201C}Play\u{201D}"),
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
