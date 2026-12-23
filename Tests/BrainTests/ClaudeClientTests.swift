import Foundation
import SwoopShared
import XCTest
@testable import SwoopBrain

final class ClaudeClientTests: XCTestCase {
    private func request(_ text: String = "go", tier: ModelTier = .haiku, summary: String? = nil) -> ModelRequest {
        ModelRequest(text: text, tier: tier, taskSummary: summary)
    }

    func testReplyLinesThenEnd() async {
        let client = ClaudeClient(launcher: FakeLauncher([[Fixture.reply("a\nb")]]))
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.lines, ["a", "b"])
        XCTAssertNil(reply.error)
    }

    func testLineIsAvailableBeforeTheReplyEnds() async throws {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\nb")]])
        let client = ClaudeClient(launcher: launcher)
        var lines = client.send(request()).makeAsyncIterator()
        client.settle()
        let first = try await lines.next()
        XCTAssertEqual(first, "a")
        launcher.processes[0].output(Fixture.blockStop + Fixture.result("a\nb"))
        let second = try await lines.next()
        XCTAssertEqual(second, "b")
        let end = try await lines.next()
        XCTAssertNil(end)
    }

    func testSameTierKeepsTheProcessAndLeavesOutTheSummary() async {
        let launcher = FakeLauncher([[Fixture.reply("a"), Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request("one", summary: "S1")))
        let reply = await collect(client.send(request("two", summary: "S2")))
        XCTAssertEqual(reply.lines, ["b"])
        client.settle()
        XCTAssertEqual(launcher.processes[0].text(0), "Task so far: S1\none")
        XCTAssertEqual(launcher.processes[0].text(1), "two")
        XCTAssertEqual(launcher.processes.count, 2, "one in use and one spare")
    }

    func testSwitchingTierStartsAnotherProcessWithTheSummary() async {
        let launcher = FakeLauncher([[Fixture.reply("a")], [], [Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request()))
        let reply = await collect(client.send(request("more", tier: .sonnet, summary: "S")))
        XCTAssertEqual(reply.lines, ["b"])
        client.settle()
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku, .haiku, .sonnet])
        XCTAssertEqual(launcher.processes[2].text(0), "Task so far: S\nmore")
        XCTAssertTrue(launcher.processes[0].isTerminated)
        XCTAssertFalse(launcher.processes[1].isTerminated, "the spare stays warm")
    }

    func testNewProcessWithoutASummaryIsRefusedDuringATask() async {
        let launcher = FakeLauncher([[Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request()))
        let reply = await collect(client.send(request(tier: .sonnet)))
        XCTAssertEqual(reply.error as? BrainError, .missingSummary)
        await client.newTask()
        let fresh = client.send(request(tier: .sonnet))
        client.settle()
        XCTAssertEqual(launcher.processes.last(where: { $0.tier == .sonnet })?.messages.count, 1, "a new task needs none")
        await client.cancel()
        _ = await collect(fresh)
    }

    func testPreparedSpareIsUsedAndReplaced() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        client.prepare()
        client.prepare(tier: .fable)
        client.settle()
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku])
        client.prepare(tier: .opus)
        client.settle()
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku, .opus])
        XCTAssertTrue(launcher.processes[0].isTerminated)
        let reply = await collect(client.send(request(tier: .opus)))
        XCTAssertEqual(reply.lines, ["a"])
        client.settle()
        XCTAssertEqual(launcher.processes.count, 3)
    }

    func testWarmingChangesTheSpareButForgetsNoRefusal() async {
        let launcher = FakeLauncher()
        let client = ClaudeClient(launcher: launcher)
        client.warm(tier: .haiku)
        client.warm(tier: .haiku)
        client.warm(tier: .fable)
        client.warm(tier: .sonnet)
        client.settle()
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku, .sonnet])
        XCTAssertTrue(launcher.processes[0].isTerminated)

        let refused = FakeLauncher([[Fixture.setUp(key: "ANTHROPIC_API_KEY")]])
        let unsafe = ClaudeClient(launcher: refused)
        _ = await collect(unsafe.send(request()))
        unsafe.settle()
        let started = refused.processes.count
        unsafe.warm(tier: .opus)
        unsafe.settle()
        XCTAssertEqual(refused.processes.count, started)
        let reply = await collect(unsafe.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .apiKeyInUse)
    }

    func testCancelStopsTheReplyAndDropsUnreadLines() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\nb\n")], [Fixture.reply("c")]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        client.settle()
        await client.cancel()
        launcher.processes[0].output(Fixture.delta("late\n"))
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, [])
        XCTAssertTrue(reply.error is CancellationError)
        client.settle()
        XCTAssertTrue(launcher.processes[0].isTerminated)
        await client.newTask()
        let next = await collect(client.send(request()))
        XCTAssertEqual(next.lines, ["c"], "the spare takes over")
    }

    func testCancelDropsUnreadLinesOfACompleteReply() async {
        let launcher = FakeLauncher([[Fixture.reply("a\nb")]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        client.settle()
        await client.cancel()
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, [])
        XCTAssertTrue(reply.error is CancellationError)
        client.settle()
        XCTAssertTrue(launcher.processes[0].isTerminated, "it would believe the dropped commands had run")
    }

    func testCancelDropsLinesWhileAProcessIsStarting() async {
        let gate = DispatchSemaphore(value: 0)
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\nb\n")]])
        let client = ClaudeClient(launcher: SlowSecondLaunch(launcher: launcher, gate: gate))
        let stream = client.send(request()) // The spare's launch now blocks the client's queue.
        await client.cancel()
        let reply = await collect(stream)
        XCTAssertTrue(reply.error is CancellationError)
        XCTAssertEqual(reply.lines, [])
        gate.signal()
        client.settle()
    }

    func testCancelWakesAWaitingReader() async {
        let client = ClaudeClient(launcher: FakeLauncher())
        let stream = client.send(request())
        let reader = Task { await collect(stream) }
        await client.cancel()
        let reply = await reader.value
        XCTAssertEqual(reply.lines, [])
        XCTAssertTrue(reply.error is CancellationError)
    }

    func testCancellingTheReadingTaskStopsTheProcess() async {
        let launcher = FakeLauncher()
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        client.settle()
        let reply = await limited {
            let reader = Task { await drain(stream) }
            reader.cancel()
            return await reader.value
        }
        XCTAssertEqual(reply.lines, [])
        XCTAssertFalse(reply.error is TookTooLong)
        client.settle()
        XCTAssertTrue(launcher.processes[0].isTerminated)
    }

    /// Stop pressed at the same moment as output, a failure or an exit arrives must never leave two threads waiting.
    func testCancellingWhileAnotherThreadAnswersNeverHangs() async {
        let thread = DispatchQueue(label: "swoop.tests.answers", attributes: .concurrent)
        let answers = [Fixture.reply("a\nb"), Fixture.start + Fixture.delta("a\n"), "not json\n"]
        for round in 0..<150 {
            let launcher = FakeLauncher([[answers[round % 3]]], thread: thread)
            let client = ClaudeClient(launcher: launcher)
            let stream = client.send(request())
            let reply = await limited {
                let reader = Task { await drain(stream) }
                await Task.yield()
                thread.async { launcher.processes.first?.exit() }
                reader.cancel()
                await client.cancel()
                return await reader.value
            }
            XCTAssertFalse(reply.error is TookTooLong, "round \(round)")
        }
    }

    func testDroppingTheStreamUnreadStopsTheProcess() async {
        let launcher = FakeLauncher()
        let client = ClaudeClient(launcher: launcher)
        var stream: AsyncThrowingStream<String, Error>? = client.send(request())
        XCTAssertNotNil(stream)
        client.settle()
        XCTAssertEqual(launcher.processes[0].messages.count, 1)
        XCTAssertFalse(launcher.processes[0].isTerminated)
        stream = nil
        client.settle()
        XCTAssertTrue(launcher.processes[0].isTerminated)
    }

    func testCancelledReaderCanTellThatTheReplyWasCut() async {
        let client = ClaudeClient(launcher: FakeLauncher([[Fixture.reply("a")]]))
        let stream = client.send(request())
        client.settle()
        let reply = await limited {
            let reader = Task { () -> Reply in
                while !Task.isCancelled { await Task.yield() }
                let reply = await drain(stream)
                return (reply.lines + (Task.isCancelled ? ["cancelled"] : []), nil)
            }
            reader.cancel()
            return await reader.value
        }
        XCTAssertEqual(reply.lines, ["cancelled"])
    }

    func testQueueCancelWakesAReaderThatIsWaiting() async {
        let queue = LineQueue()
        let stream = queue.stream(onAbandon: {})
        let reader = Task { await collect(stream) }
        for _ in 0..<1_000_000 where !queue.isAwaited { await Task.yield() }
        XCTAssertTrue(queue.isAwaited)
        queue.cancel()
        let reply = await reader.value
        XCTAssertTrue(reply.error is CancellationError)
    }

    /// A reader that sends again the moment it is woken must get a new process, not the one being stopped.
    func testSendingAgainStraightAfterATimeoutIsAnswered() async {
        for round in 0..<20 {
            let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a")], [Fixture.reply("b")]])
            let timer = FakeTimer()
            let client = ClaudeClient(launcher: launcher, delay: { _, work in timer.add(work) })
            let stream = client.send(request())
            client.settle()
            let again = request("again")
            let reader = Task { () -> [Reply] in
                let first = await collect(stream)
                return [first, await collect(client.send(again))]
            }
            for _ in 1...ClaudeClient.silenceChecks { timer.fire() }
            let replies = await reader.value
            XCTAssertEqual(replies[0].error as? BrainError, .timedOut, "round \(round)")
            XCTAssertEqual(replies[1].lines, ["b"], "round \(round)")
        }
    }

    func testNewTaskRacingARequestNeverLeavesItWaiting() async {
        for round in 0..<50 {
            let launcher = FakeLauncher([[Fixture.reply("a")], [Fixture.reply("b")]])
            let client = ClaudeClient(launcher: launcher)
            _ = await collect(client.send(request()))
            client.settle()
            let ending = Task { await client.newTask() }
            let reply = await collect(client.send(request()))
            await ending.value
            // Sent first, it is cancelled. Sent second, it is answered.
            XCTAssertTrue(reply.lines == ["b"] || reply.error is CancellationError, "round \(round)")
        }
    }

    func testSecondSendReplacesTheFirst() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("old\n")], [Fixture.reply("new")]])
        let client = ClaudeClient(launcher: launcher)
        let first = client.send(request())
        client.settle()
        let second = await collect(client.send(request(summary: "S")))
        let old = await collect(first)
        XCTAssertEqual(second.lines, ["new"])
        XCTAssertEqual(old.lines, [])
        XCTAssertTrue(old.error is CancellationError)
    }

    func testAnOldReaderCannotStopANewerReply() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("old\n")], [Fixture.start + Fixture.delta("new\n")]])
        let client = ClaudeClient(launcher: launcher)
        var old: AsyncThrowingStream<String, Error>? = client.send(request())
        client.settle()
        XCTAssertNotNil(old)
        let stream = client.send(request(summary: "S"))
        client.settle()
        old = nil
        client.settle()
        XCTAssertFalse(launcher.processes[1].isTerminated)
        launcher.processes[1].output(Fixture.stop("end_turn") + Fixture.result("new"))
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, ["new"])
    }

    func testExitMidReplyRunsNothingMore() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\n{\"cmd\":")], [Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        client.settle()
        launcher.processes[0].exit(code: 3)
        launcher.processes[0].exit(code: 3)
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, [], "waiting lines are dropped")
        XCTAssertEqual(reply.error as? BrainError, .processExited(code: 3))
        let next = await collect(client.send(request(summary: "S")))
        XCTAssertEqual(next.lines, ["b"])
    }

    func testFailureDropsLinesThatWereWaiting() async {
        let cases: [(String, BrainError)] = [
            (Fixture.stop("tool_use"), .toolUse), (Fixture.stop("refusal"), .refused), ("not json\n", .brokenStream),
        ]
        for (bad, expected) in cases {
            let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\nb\n")]])
            let client = ClaudeClient(launcher: launcher)
            let stream = client.send(request())
            client.settle()
            launcher.processes[0].output(bad)
            let reply = await collect(stream)
            XCTAssertEqual(reply.lines, [])
            XCTAssertEqual(reply.error as? BrainError, expected)
        }
    }

    func testSpareThatExitsIsNotUsed() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        client.prepare()
        client.settle()
        launcher.processes[0].exit()
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.lines, ["a"])
    }

    func testRequestIsSentAgainOnceIfAWarmProcessWasDead() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        client.prepare()
        let stream = client.send(request("hello"))
        client.settle()
        launcher.processes[0].exit()
        client.settle()
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, ["a"])
        XCTAssertEqual(launcher.processes[1].text(0), "hello")
    }

    func testRequestIsNotSentMoreThanTwice() async {
        let launcher = FakeLauncher(Array(repeating: [FakeProcess.exits], count: 10))
        let client = ClaudeClient(launcher: launcher)
        client.prepare()
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .endedAtOnce(code: 4))
        client.settle()
        XCTAssertEqual(launcher.processes.map(\.messages.count).reduce(0, +), 2)
    }

    func testUnsafeStartIsRememberedUntilPrepared() async {
        let starts: [(String, BrainError)] = [
            (Fixture.setUp(key: "ANTHROPIC_API_KEY"), .apiKeyInUse), (Fixture.setUp(tools: ["Bash"]), .toolUse),
            (Fixture.messageStart, .unsafeStart),
        ]
        for (start, expected) in starts {
            let launcher = FakeLauncher([[start], [Fixture.reply("a")]])
            let client = ClaudeClient(launcher: launcher)
            for _ in 1...2 {
                let reply = await collect(client.send(request()))
                XCTAssertEqual(reply.error as? BrainError, expected)
            }
            client.settle()
            XCTAssertEqual(launcher.processes.map(\.messages.count).reduce(0, +), 1, "the second was not sent")
            client.prepare()
            let reply = await collect(client.send(request()))
            XCTAssertEqual(reply.lines, ["a"])
        }
    }

    func testFailedReplyThatHandedOnNothingNeedsNoSummary() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\n") + "not json\n"], [Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        let failed = await collect(client.send(request()))
        XCTAssertEqual(failed.error as? BrainError, .brokenStream)
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.lines, ["b"])
    }

    func testReplyThatNeverEndsIsGivenUp() async {
        let launcher = FakeLauncher()
        let timer = FakeTimer()
        let client = ClaudeClient(launcher: launcher, delay: { _, work in timer.add(work) })
        let stream = client.send(request())
        client.settle()
        for _ in 1...ClaudeClient.longestReplyChecks {
            launcher.processes[0].output(Fixture.json(["type": "system", "subtype": "made_up_retry"]))
            timer.fire()
        }
        let reply = await collect(stream)
        XCTAssertEqual(reply.error as? BrainError, .timedOut)
    }

    func testProcessThatEndsAtOnceIsReportedWithItsCode() async {
        let launcher = FakeLauncher()
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        client.settle()
        launcher.processes[0].exit(code: 9)
        let reply = await collect(stream)
        XCTAssertEqual(reply.error as? BrainError, .endedAtOnce(code: 9))
    }

    func testToolUseAndBrokenOutputStopTheProcess() async {
        let tool = Fixture.event(["type": "content_block_start", "content_block": ["type": "tool_use"]])
        for (output, expected) in [(tool, BrainError.toolUse), ("not json\n", BrainError.brokenStream)] {
            let launcher = FakeLauncher([[Fixture.start + output + Fixture.delta("a\n")]])
            let client = ClaudeClient(launcher: launcher)
            let reply = await collect(client.send(request()))
            XCTAssertEqual(reply.lines, [])
            XCTAssertEqual(reply.error as? BrainError, expected)
            client.settle()
            XCTAssertTrue(launcher.processes[0].isTerminated)
        }
    }

    private let missingModel = Fixture.errorResult("The model opus or haiku may not exist")

    func testUnavailableModelIsHiddenUntilPrepared() async {
        let launcher = FakeLauncher([[missingModel]])
        let client = ClaudeClient(launcher: launcher)
        let before = await client.availableTiers()
        XCTAssertEqual(before, ModelTier.allCases)
        let reply = await collect(client.send(request(tier: .opus)))
        XCTAssertEqual(reply.error as? BrainError, .modelUnavailable(.opus))
        let after = await client.availableTiers()
        XCTAssertEqual(after, [.haiku, .sonnet, .fable])
        client.settle()
        let count = launcher.processes.count
        let again = await collect(client.send(request(tier: .opus)))
        XCTAssertEqual(again.error as? BrainError, .modelUnavailable(.opus))
        client.settle()
        XCTAssertEqual(launcher.processes.count, count, "a hidden model is not started again")
        client.prepare()
        client.settle()
        let cleared = await client.availableTiers()
        XCTAssertEqual(cleared, ModelTier.allCases)
    }

    func testUnavailableModelIsNotKeptWarm() async {
        let launcher = FakeLauncher([[]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        client.settle()
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku, .haiku])
        launcher.processes[0].output(missingModel)
        let reply = await collect(stream)
        XCTAssertEqual(reply.error as? BrainError, .modelUnavailable(.haiku))
        client.settle()
        XCTAssertTrue(launcher.processes[1].isTerminated, "the spare could only fail as well")
        _ = await collect(client.send(request()))
        client.settle()
        XCTAssertEqual(launcher.processes.count, 2)
    }

    func testFableIsRefusedWithoutApproval() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        let refused = await collect(client.send(request(tier: .fable)))
        XCTAssertEqual(refused.error as? BrainError, .fableNotConfirmed)
        client.settle()
        XCTAssertFalse(launcher.processes.contains { $0.tier == .fable })
        var router = ModelRouter()
        _ = router.startTask("use fable to click play")
        _ = router.answerFable(approved: true)
        let reply = await collect(client.send(request(tier: .fable), fableApproval: router.fableApproval))
        XCTAssertEqual(reply.lines, ["a"])
        let later = await collect(client.send(request(tier: .fable)))
        XCTAssertEqual(later.error as? BrainError, .fableNotConfirmed, "approval goes with each request")
    }

    func testNewTaskUsesACleanProcess() async {
        let launcher = FakeLauncher([[Fixture.reply("a")], [Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request()))
        await client.newTask()
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.lines, ["b"])
        client.settle()
        XCTAssertTrue(launcher.processes[0].isTerminated)
    }

    func testNewTaskAndShutdownEndAReplyInProgress() async {
        for isShutdown in [false, true] {
            let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\n")]])
            let client = ClaudeClient(launcher: launcher)
            let stream = client.send(request())
            client.settle()
            if isShutdown {
                client.shutdown()
            } else {
                await client.newTask()
            }
            let reply = await collect(stream)
            XCTAssertEqual(reply.lines, [])
            XCTAssertTrue(reply.error is CancellationError)
            client.settle()
            XCTAssertTrue(launcher.processes[0].isTerminated)
        }
    }

    func testReleasingTheClientEndsTheReply() async {
        let launcher = FakeLauncher()
        var client: ClaudeClient? = ClaudeClient(launcher: launcher)
        let stream = client?.send(request())
        client?.settle()
        client = nil
        guard let stream else { return XCTFail("no stream") }
        let reply = await collect(stream)
        XCTAssertTrue(reply.error is CancellationError)
        XCTAssertTrue(launcher.processes.allSatisfy(\.isTerminated))
    }

    func testSilenceEndsTheReply() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a")]])
        let timer = FakeTimer()
        let client = ClaudeClient(launcher: launcher, delay: { _, work in timer.add(work) })
        let stream = client.send(request())
        client.settle()
        for _ in 1..<ClaudeClient.silenceChecks { timer.fire() }
        launcher.processes[0].output(Fixture.delta("b")) // Output starts the count again.
        for _ in 1..<ClaudeClient.silenceChecks { timer.fire() }
        XCTAssertFalse(launcher.processes[0].isTerminated)
        timer.fire()
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, [])
        XCTAssertEqual(reply.error as? BrainError, .timedOut)
        client.settle()
        XCTAssertTrue(launcher.processes[0].isTerminated)
    }

    func testLaunchErrorIsReported() async {
        let client = ClaudeClient(launcher: FakeLauncher(error: .claudeNotFound))
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .claudeNotFound)
    }

    func testShutdownStopsEverythingAndWaits() async {
        let launcher = FakeLauncher([[Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request()))
        client.shutdown()
        XCTAssertTrue(launcher.processes.allSatisfy(\.isTerminated))
        XCTAssertTrue(launcher.processes.allSatisfy(\.wasWaitedFor))
        let count = launcher.processes.count
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .launchFailed)
        XCTAssertEqual(launcher.processes.count, count)
    }
}

/// Holds up every launch after the first until the test lets it go.
private final class SlowSecondLaunch: ProcessLaunching, @unchecked Sendable {
    private let launcher: FakeLauncher
    private let gate: DispatchSemaphore

    init(launcher: FakeLauncher, gate: DispatchSemaphore) {
        self.launcher = launcher
        self.gate = gate
    }

    func launch(
        tier: ModelTier,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32?) -> Void
    ) throws -> BrainProcess {
        if !launcher.processes.isEmpty {
            gate.wait()
            gate.signal()
        }
        return try launcher.launch(tier: tier, onOutput: onOutput, onExit: onExit)
    }
}
