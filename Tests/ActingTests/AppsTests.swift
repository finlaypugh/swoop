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
            XCTAssertNotNil(expected, "\(error)", line: line)
            XCTAssertEqual(error as? ActingError, expected, line: line)
        }
    }

    /// Nothing here touches a real app.
    private func fakes() -> WorkspaceApps {
        WorkspaceApps(
            locate: { _ in "/Applications/Notes.app" }, running: { [] }, launch: { $1(.success(42)) }, front: { 42 },
            sleep: { _ in })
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

    func testAnAliasFileIsFoundWithoutListingAnyFolder() {
        let found = AppLocator.find(
            "chrome", in: ["/one"], exists: { $0 == "/one/Google Chrome.app" },
            listing: { _ in
                XCTFail("listed a folder")
                return nil
            })
        XCTAssertEqual(found, "/one/Google Chrome.app")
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
        var apps = fakes()
        let polls = OSAllocatedUnfairLock(initialState: 0)
        apps.sleep = { _ in polls.withLock { $0 += 1 } }
        apps.front = { polls.withLock { $0 } >= 3 ? 42 : 7 }
        await expect(nil) { try await apps.open(named: "Notes", start: {}, check: {}) }
        XCTAssertEqual(polls.withLock { $0 }, 3)

        apps.front = { 7 }
        await expect(.appNotInFront("Notes")) { try await apps.open(named: "Notes", start: {}, check: {}) }
        await expect(.stopped) {
            let end = polls.withLock { $0 } + 2
            try await apps.open(named: "Notes", start: {}, check: {
                if polls.withLock({ $0 }) >= end { throw ActingError.stopped }
            })
        }
        apps.launch = { $1(.failure(CocoaError(.fileNoSuchFile))) }
        await expect(.appRefused("Notes")) { try await apps.open(named: "Notes", start: {}, check: {}) }
        apps.locate = { _ in nil }
        await expect(.appNotFound("Notes")) { try await apps.open(named: "Notes", start: {}, check: {}) }

        // An unreadable folder does not matter for an app that is running anyway.
        apps = fakes()
        apps.locate = { throw ActingError.appFoldersUnreadable($0) }
        await expect(.appFoldersUnreadable("Notes")) { try await apps.open(named: "Notes", start: {}, check: {}) }
        let box = MainActorBox([app(42, name: "Notes")])
        apps.running = { box.apps }
        await expect(nil) { try await apps.open(named: "Notes", start: {}, check: {}) }
    }

    @MainActor
    func testStopBeforeALaunchPreventsIt() async {
        let isStopped = OSAllocatedUnfairLock(initialState: false)
        let launches = OSAllocatedUnfairLock(initialState: 0)
        var apps = fakes()
        apps.locate = { _ in
            isStopped.withLock { $0 = true }
            return "/Applications/Notes.app"
        }
        apps.launch = { launches.withLock { $0 += 1 }; $1(.success(42)) }
        await expect(.stopped) {
            try await apps.open(
                named: "Notes", start: { if isStopped.withLock({ $0 }) { throw ActingError.stopped } }, check: {})
        }
        XCTAssertEqual(launches.withLock { $0 }, 0)
    }

    @MainActor
    func testALaunchThatHangsCanBeStoppedAndEnds() async {
        let polls = OSAllocatedUnfairLock(initialState: 0)
        var apps = fakes()
        apps.launch = { _, _ in }
        apps.sleep = { _ in polls.withLock { $0 += 1 } }
        await expect(.stopped) {
            try await apps.open(named: "Notes", start: {}, check: {
                if polls.withLock({ $0 }) == 3 { throw ActingError.stopped }
            })
        }
        XCTAssertEqual(polls.withLock { $0 }, 3)
        await expect(.appTooSlow("Notes")) { try await apps.open(named: "Notes", start: {}, check: {}) }
    }

    @MainActor
    func testStopBeforeQuittingAsksNoApp() async {
        let asked = OSAllocatedUnfairLock(initialState: [Int32]())
        var apps = fakes()
        let box = MainActorBox([app(1, name: "Notes", quits: false, asked: asked)])
        apps.running = { box.apps }
        await expect(.stopped) {
            try await apps.quit(named: "Notes", start: { throw ActingError.stopped }, check: {})
        }
        XCTAssertEqual(asked.withLock { $0 }, [])
        // And one while waiting for it to quit ends the wait.
        await expect(.stopped) {
            try await apps.quit(named: "Notes", start: {}, check: { throw ActingError.stopped })
        }
        XCTAssertEqual(asked.withLock { $0 }, [1])
    }

    @MainActor
    func testQuit() async {
        let asked = OSAllocatedUnfairLock(initialState: [Int32]())
        let apps = fakes()
        await expect(.appNotRunning("Notes")) { try await apps.quit(named: "Notes", start: {}, check: {}) }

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
        await expect(expected) { try await apps.quit(named: "Notes", start: {}, check: {}) }
    }

    @MainActor
    private final class MainActorBox {
        let apps: [RunningApp]
        init(_ apps: [RunningApp]) { self.apps = apps }
    }
}

final class AppNameTests: XCTestCase {
    private func find(_ name: String, among apps: [String]) -> String? {
        AppLocator.find(name, in: ["/apps"]) { $0 == "/apps" ? apps.map { $0 + ".app" } : nil }
    }

    func testOnlyBrowsersTakeAWebsite() {
        XCTAssertTrue(WorkspaceApps.isBrowser("com.google.Chrome"))
        XCTAssertTrue(WorkspaceApps.isBrowser("com.google.Chrome.canary"))
        XCTAssertFalse(WorkspaceApps.isBrowser("com.google.Chrome.app.abcdef"))
        XCTAssertFalse(WorkspaceApps.isBrowser("com.apple.mail"))
    }

    @MainActor
    func testAWebsiteOpensInTheBrowserInFront() async throws {
        let used = OSAllocatedUnfairLock<[URL?]>(initialState: [])
        var apps = WorkspaceApps(
            locate: { _ in nil }, running: { [] }, launch: { _, _ in }, front: { 42 }, sleep: { _ in })
        apps.browse = { _, browser, done in
            used.withLock { $0.append(browser) }
            done(.success(42))
        }
        try await apps.visit(.youtube, start: {}, check: {})
        apps.frontBrowser = { URL(fileURLWithPath: "/Applications/Google Chrome.app") }
        try await apps.visit(.youtube, start: {}, check: {})
        XCTAssertEqual(used.withLock { $0.map { $0?.lastPathComponent } }, [nil, "Google Chrome.app"])
    }

    func testAShortNameFindsTheOneApp() {
        XCTAssertEqual(find("Chrome", among: ["Google Chrome", "Notes"]), "/apps/Google Chrome.app")
        XCTAssertEqual(find("Word", among: ["Microsoft Word", "WordPad Extra"]), "/apps/Microsoft Word.app")
        XCTAssertEqual(find("VS Code", among: ["Visual Studio Code"]), "/apps/Visual Studio Code.app")
        XCTAssertEqual(find("Studio Code", among: ["Visual Studio Code"]), "/apps/Visual Studio Code.app")
        XCTAssertEqual(find("Chrome", among: ["Chrome", "Google Chrome"]), "/apps/Chrome.app")
    }

    func testAPartOfANameCanBeLeftOut() {
        let listing: (String) -> [String]? = { $0 == "/apps" ? ["Activity Monitor.app", "Google Chrome.app"] : nil }
        XCTAssertNil(AppLocator.find("Monitor", in: ["/apps"], allowsPartial: false, listing: listing))
        XCTAssertEqual(
            AppLocator.find("Chrome", in: ["/apps"], allowsPartial: false, listing: listing),
            "/apps/Google Chrome.app")
    }

    func testAnUnclearOrPartWordNameOpensNothing() {
        XCTAssertNil(find("Player", among: ["First Player", "Second Player"]))
        XCTAssertNil(find("Chrom", among: ["Google Chrome"]))
        XCTAssertNil(find("Code Studio", among: ["Visual Studio Code"]))
    }
}
