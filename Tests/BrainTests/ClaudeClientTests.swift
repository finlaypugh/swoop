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
        let first = try await lines.next()
        XCTAssertEqual(first, "a")
        launcher.processes[0].output(Fixture.blockStop + Fixture.result())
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
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku, .haiku, .sonnet])
        XCTAssertEqual(launcher.processes[2].text(0), "Task so far: S\nmore")
        XCTAssertTrue(launcher.processes[0].isTerminated)
        XCTAssertFalse(launcher.processes[1].isTerminated, "the spare stays warm")
    }

    func testPreparedSpareIsUsedAndReplaced() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        client.prepare()
        client.prepare(tier: .fable)
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku])
        client.prepare(tier: .opus)
        XCTAssertEqual(launcher.processes.map(\.tier), [.haiku, .opus])
        XCTAssertTrue(launcher.processes[0].isTerminated)
        let reply = await collect(client.send(request(tier: .opus)))
        XCTAssertEqual(reply.lines, ["a"])
        XCTAssertEqual(launcher.processes.count, 3)
    }

    func testCancelStopsTheReplyAndDropsUnreadLines() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\nb\n")], [Fixture.reply("c")]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        await client.cancel()
        launcher.processes[0].output(Fixture.delta("late\n"))
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, [])
        XCTAssertTrue(reply.error is CancellationError)
        XCTAssertTrue(launcher.processes[0].isTerminated)
        let next = await collect(client.send(request()))
        XCTAssertEqual(next.lines, ["c"], "the spare takes over")
    }

    func testCancelDropsUnreadLinesOfACompleteReply() async {
        let launcher = FakeLauncher([[Fixture.reply("a\nb")]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        await client.cancel()
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, [])
        XCTAssertTrue(reply.error is CancellationError)
        XCTAssertFalse(launcher.processes[0].isTerminated)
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
        let reader = Task { await collect(stream) }
        reader.cancel()
        let reply = await reader.value
        XCTAssertEqual(reply.lines, [])
        XCTAssertTrue(launcher.processes[0].isTerminated)
    }

    func testSecondSendReplacesTheFirst() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("old\n")], [Fixture.reply("new")]])
        let client = ClaudeClient(launcher: launcher)
        let first = client.send(request())
        let second = await collect(client.send(request()))
        let old = await collect(first)
        XCTAssertEqual(second.lines, ["new"])
        XCTAssertEqual(old.lines, [])
        XCTAssertTrue(old.error is CancellationError)
    }

    func testExitMidReplyFails() async {
        let launcher = FakeLauncher([[Fixture.start + Fixture.delta("a\n{\"cmd\":")], [Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        let stream = client.send(request())
        launcher.processes[0].exit()
        launcher.processes[0].exit()
        let reply = await collect(stream)
        XCTAssertEqual(reply.lines, ["a"], "the unfinished line is not handed on")
        XCTAssertEqual(reply.error as? BrainError, .processExited)
        let next = await collect(client.send(request()))
        XCTAssertEqual(next.lines, ["b"])
    }

    func testSpareThatExitsIsNotUsed() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        client.prepare()
        launcher.processes[0].exit()
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.lines, ["a"])
    }

    func testToolUseAndBrokenOutputStopTheProcess() async {
        let tool = Fixture.event(["type": "content_block_start", "content_block": ["type": "tool_use"]])
        for (output, expected) in [(tool, BrainError.toolUse), ("not json\n", BrainError.brokenStream)] {
            let launcher = FakeLauncher([[Fixture.start + output + Fixture.delta("a\n")]])
            let client = ClaudeClient(launcher: launcher)
            let reply = await collect(client.send(request()))
            XCTAssertEqual(reply.lines, [])
            XCTAssertEqual(reply.error as? BrainError, expected)
            XCTAssertTrue(launcher.processes[0].isTerminated)
        }
    }

    func testUnavailableModelIsHidden() async {
        let launcher = FakeLauncher([[Fixture.errorResult("no such model", status: 404)]])
        let client = ClaudeClient(launcher: launcher)
        let before = await client.availableTiers()
        XCTAssertEqual(before, ModelTier.allCases)
        let reply = await collect(client.send(request(tier: .opus)))
        XCTAssertEqual(reply.error as? BrainError, .modelUnavailable(.opus))
        let after = await client.availableTiers()
        XCTAssertEqual(after, [.haiku, .sonnet, .fable])
        let count = launcher.processes.count
        let again = await collect(client.send(request(tier: .opus)))
        XCTAssertEqual(again.error as? BrainError, .modelUnavailable(.opus))
        XCTAssertEqual(launcher.processes.count, count, "a hidden model is not started again")
    }

    func testUnavailableModelIsNotKeptWarm() async {
        let launcher = FakeLauncher([[Fixture.errorResult("no such model", status: 404)]])
        let client = ClaudeClient(launcher: launcher)
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .modelUnavailable(.haiku))
        client.prepare()
        XCTAssertEqual(launcher.processes.count, 1)
    }

    func testFableIsRefusedUntilAllowed() async {
        let launcher = FakeLauncher([[], [Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        let refused = await collect(client.send(request(tier: .fable)))
        XCTAssertEqual(refused.error as? BrainError, .fableNotConfirmed)
        XCTAssertFalse(launcher.processes.contains { $0.tier == .fable })
        client.allowFable()
        let reply = await collect(client.send(request(tier: .fable)))
        XCTAssertEqual(reply.lines, ["a"])
    }

    func testNewTaskUsesACleanProcess() async {
        let launcher = FakeLauncher([[Fixture.reply("a")], [Fixture.reply("b")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request()))
        await client.newTask()
        XCTAssertTrue(launcher.processes[0].isTerminated)
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.lines, ["b"])
    }

    func testLaunchErrorIsReported() async {
        let client = ClaudeClient(launcher: FakeLauncher(error: .claudeNotFound))
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .claudeNotFound)
    }

    func testShutdownStopsEverything() async {
        let launcher = FakeLauncher([[Fixture.reply("a")]])
        let client = ClaudeClient(launcher: launcher)
        _ = await collect(client.send(request()))
        client.shutdown()
        XCTAssertTrue(launcher.processes.allSatisfy(\.isTerminated))
        let reply = await collect(client.send(request()))
        XCTAssertEqual(reply.error as? BrainError, .launchFailed)
        XCTAssertEqual(launcher.processes.count, 2)
    }
}
