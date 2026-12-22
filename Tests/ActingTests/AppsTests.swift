import XCTest
import os
@testable import SwoopActing

final class AppsTests: XCTestCase {
    @MainActor
    private func expect(_ expected: ActingError?, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTAssertNil(expected, line: line)
        } catch {
            XCTAssertEqual(error as? ActingError, expected, line: line)
        }
    }

    private func app(
        _ processID: Int32, name: String?, file: String = "Notes", accepts: Bool = true, quits: Bool = true,
        asked: OSAllocatedUnfairLock<[Int32]> = OSAllocatedUnfairLock(initialState: [])
    ) -> RunningApp {
        RunningApp(
            processID: processID, name: name, bundleURL: URL(fileURLWithPath: "/Applications/\(file).app"),
            terminate: {
                asked.withLock { $0.append(processID) }
                return accepts
            },
            isTerminated: { quits && asked.withLock { $0.contains(processID) } })
    }

    func testAppNames() {
        XCTAssertEqual(AppLocator.cleanName(" Notes.app "), "Notes")
        XCTAssertNil(AppLocator.cleanName("../Notes"))
        XCTAssertNil(AppLocator.cleanName("/usr/bin/true"))
        XCTAssertNil(AppLocator.cleanName(""))
        let found = AppLocator.find("notes", in: ["/one", "/two"]) { $0 == "/two" ? ["Notes.app"] : ["Other.app"] }
        XCTAssertEqual(found, "/two/Notes.app")
        XCTAssertNil(AppLocator.find("Mail", in: ["/one"]) { _ in [] })
    }

    func testFindsAppsThatAListingMisses() {
        XCTAssertTrue(AppLocator.standardDirectories.contains("/System/Cryptexes/App/System/Applications"))
        let safari = AppLocator.find(
            "Safari", in: ["/one", "/two"], exists: { $0 == "/two/Safari.app" }, listing: { _ in [] })
        XCTAssertEqual(safari, "/two/Safari.app")

        let folders = ["/one": ["Suite", "readme.txt", "Calc.app"], "/one/Suite": ["Draw.app", "Deeper"]]
        XCTAssertEqual(AppLocator.find("draw", in: ["/one"]) { folders[$0] }, "/one/Suite/Draw.app")
        let translated = AppLocator.find(
            "rechner", in: ["/one"], displayName: { $0 == "/one/Calc.app" ? "Rechner.app" : nil },
            listing: { folders[$0] })
        XCTAssertEqual(translated, "/one/Calc.app")
    }

    func testRunningAppsMatchBothNames() {
        let calculator = app(1, name: "Rechner", file: "Calculator")
        XCTAssertTrue(calculator.isCalled("rechner"))
        XCTAssertTrue(calculator.isCalled("Calculator"))
        XCTAssertFalse(calculator.isCalled("Calc"))
        XCTAssertFalse(RunningApp(processID: 1, terminate: { true }, isTerminated: { true }).isCalled("Calc"))
    }

    @MainActor
    func testOpenWaitsForTheAppToComeToTheFront() async {
        var apps = WorkspaceApps()
        let polls = OSAllocatedUnfairLock(initialState: 0)
        apps.locate = { _ in "/Applications/Notes.app" }
        apps.running = { [] }
        apps.launch = { _ in 42 }
        apps.sleep = { _ in polls.withLock { $0 += 1 } }
        apps.front = { polls.withLock { $0 } >= 3 ? 42 : 7 }
        await expect(nil) { try await apps.open(named: "Notes", check: {}) }
        XCTAssertEqual(polls.withLock { $0 }, 3)

        apps.front = { 7 }
        await expect(.appNotInFront("Notes")) { try await apps.open(named: "Notes", check: {}) }
        await expect(.stopped) {
            let end = polls.withLock { $0 } + 2
            try await apps.open(named: "Notes", check: {
                if polls.withLock({ $0 }) >= end { throw ActingError.stopped }
            })
        }
        apps.launch = { _ in throw CocoaError(.fileNoSuchFile) }
        await expect(.appRefused("Notes")) { try await apps.open(named: "Notes", check: {}) }
        apps.locate = { _ in nil }
        await expect(.appNotFound("Notes")) { try await apps.open(named: "Notes", check: {}) }
    }

    @MainActor
    func testQuit() async {
        let asked = OSAllocatedUnfairLock(initialState: [Int32]())
        var apps = WorkspaceApps()
        apps.sleep = { _ in }
        apps.running = { [] }
        await expect(.appNotRunning("Notes")) { try await apps.quit(named: "Notes", check: {}) }

        let two = [app(1, name: "Notes", asked: asked), app(2, name: "Notes", asked: asked)]
        await quit(two, apps, expect: nil)
        XCTAssertEqual(asked.withLock { $0 }, [1, 2])

        // One that refuses does not keep the other from being asked.
        asked.withLock { $0 = [] }
        let refusing = app(1, name: "Notes", accepts: false, quits: false, asked: asked)
        await quit([refusing, app(2, name: "Notes", asked: asked)], apps, expect: .appRefused("Notes"))
        XCTAssertEqual(asked.withLock { $0 }, [1, 2])

        await quit([app(1, name: "Notes", quits: false)], apps, expect: .appStillRunning("Notes"))
        let own = app(SwoopWindows.ownProcessID, name: "Notes")
        await quit([own], apps, expect: .invalidAction("Swoop does not quit itself"))
    }

    @MainActor
    private func quit(_ running: [RunningApp], _ apps: WorkspaceApps, expect expected: ActingError?) async {
        let box = MainActorBox(running)
        var apps = apps
        apps.running = { box.apps }
        do {
            try await apps.quit(named: "Notes", check: {})
            XCTAssertNil(expected)
        } catch {
            XCTAssertEqual(error as? ActingError, expected)
        }
    }

    @MainActor
    private final class MainActorBox {
        let apps: [RunningApp]
        init(_ apps: [RunningApp]) { self.apps = apps }
    }
}
