import SwoopShared
import XCTest
@testable import SwoopBrain

/// Runs small shell scripts in place of `claude`. Nothing here contacts a model.
final class ClaudeLauncherTests: XCTestCase {
    /// Set only once the folder exists, so tear-down can never delete anything else.
    private var made: URL?
    private var folder: URL { made ?? URL(fileURLWithPath: "/no/such/folder") }

    override func setUpWithError() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("swoop-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        made = url
    }

    override func tearDownWithError() throws {
        if let made { try FileManager.default.removeItem(at: made) }
        made = nil
    }

    private func program(_ path: String, _ body: String = "exit 0") throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func client(_ program: URL, environment: [String: String] = [:]) -> ClaudeClient {
        ClaudeClient(launcher: ClaudeLauncher(
            userPath: program.path, home: folder, environment: environment, temporaryFolder: folder
        ))
    }

    func testArgumentsTurnEverythingOff() {
        let arguments = ClaudeCommand.arguments(tier: .sonnet)
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
        }
        XCTAssertEqual(value(after: "--tools"), "")
        XCTAssertEqual(value(after: "--setting-sources"), "")
        XCTAssertEqual(value(after: "--mcp-config"), "{\"mcpServers\":{}}")
        XCTAssertEqual(value(after: "--model"), "sonnet")
        XCTAssertEqual(value(after: "--effort"), "medium")
        XCTAssertEqual(value(after: "--system-prompt"), CommandProtocol.systemPrompt)
        XCTAssertEqual(value(after: "--input-format"), "stream-json")
        XCTAssertEqual(value(after: "--output-format"), "stream-json")
        for flag in ["-p", "--verbose", "--include-partial-messages", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence", "--no-chrome"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        XCTAssertFalse(arguments.contains { $0.contains("dangerously") })
    }

    func testKeysAndTokensAreNotPassedOn() {
        let environment = ClaudeCommand.environment(from: [
            "HOME": "/Users/example", "PATH": "relative:/usr/bin:/somewhere", "ANTHROPIC_API_KEY": "made-up", "ANTHROPIC_AUTH_TOKEN": "made-up",
            "ANTHROPIC_BASE_URL": "made-up", "CLAUDE_CODE_OAUTH_TOKEN": "made-up", "CLAUDE_CODE_USE_BEDROCK": "1",
            "AWS_SECRET_ACCESS_KEY": "made-up", "OTHER": "made-up",
        ], executable: URL(fileURLWithPath: "/opt/example/claude"))
        XCTAssertEqual(
            Set(environment.keys),
            [
                "HOME", "PATH", "CLAUDE_CODE_SAFE_MODE", "CLAUDE_CODE_DISABLE_AUTO_MEMORY",
                "CLAUDE_CODE_DISABLE_NONSTREAMING_FALLBACK",
            ]
        )
        XCTAssertEqual(environment["PATH"]?.hasPrefix("/opt/example:"), true)
        XCTAssertEqual(environment["PATH"]?.hasSuffix("/sbin:/somewhere"), true, "the inherited path comes last")
        XCTAssertTrue(ClaudeCommand.inherited().keys.allSatisfy { $0 == "PATH" || ClaudeCommand.keptVariables.contains($0) })
    }

    private func locate(_ userPath: String? = nil, searchPath: String? = nil) throws -> String {
        try ClaudeCommand.locate(userPath: userPath, home: folder, searchPath: searchPath, system: []).path
    }

    func testFindsTheProgram() throws {
        XCTAssertThrowsError(try locate()) { XCTAssertEqual($0 as? BrainError, .claudeNotFound) }
        let listed = try program("listed/claude")
        XCTAssertEqual(try locate(searchPath: "relative:\(listed.deletingLastPathComponent().path)"), listed.path)
        let fnm = try program(".local/share/fnm/node-versions/v20.0.0/installation/bin/claude")
        XCTAssertEqual(try locate(), fnm.path)
        _ = try program(".nvm/versions/node/v9.0.0/bin/claude")
        let newest = try program(".nvm/versions/node/v20.0.0/bin/claude")
        XCTAssertEqual(try locate(), newest.path)
        let shim = try program(".asdf/shims/claude")
        XCTAssertEqual(try locate(), shim.path)
        let personal = try program(".local/bin/claude")
        XCTAssertEqual(try locate(""), personal.path)
        XCTAssertEqual(try locate("~/listed/claude"), listed.path)
    }

    func testBadUserPathSaysWhyAndIsNotReplaced() throws {
        _ = try program(".local/bin/claude")
        let plain = folder.appendingPathComponent("plain")
        try Data().write(to: plain)
        let cases: [(String, PathProblem)] = [
            ("claude", .notAbsolute), ("/no/such/claude", .missing), (folder.path, .isFolder), (plain.path, .notExecutable),
        ]
        for (path, problem) in cases {
            XCTAssertThrowsError(try locate(path)) { XCTAssertEqual($0 as? BrainError, .badClaudePath(problem)) }
        }
    }

    func testFolderIsReusedAndEmptied() throws {
        let launcher = ClaudeLauncher(home: folder, environment: [:], temporaryFolder: folder)
        let first = try launcher.emptyFolder()
        try Data().write(to: first.appendingPathComponent("CLAUDE.md"))
        XCTAssertEqual(try launcher.emptyFolder(), first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: first.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testLinkInPlaceOfTheFolderIsRefusedAndItsTargetKept() throws {
        let target = folder.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data().write(to: target.appendingPathComponent("keep"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("swoop-empty"), withDestinationURL: target
        )
        let launcher = ClaudeLauncher(home: folder, environment: [:], temporaryFolder: folder)
        XCTAssertThrowsError(try launcher.emptyFolder()) { XCTAssertEqual($0 as? BrainError, .folderUnavailable) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["keep"])
    }

    func testRealProcessAnswersTwice() async throws {
        // The second line reports the process, whether the key got through, and how many files are in its folder.
        let probe = "$$ ${ANTHROPIC_API_KEY-unset} $(ls -A | wc -l | tr -d ' ')"
        let text = "a\nPROBE"
        let output = (Fixture.start + Fixture.blockStart + Fixture.delta(text) + Fixture.blockStop + Fixture.result(text))
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "PROBE", with: probe)
        let script = "while IFS= read -r line; do\ncat <<EOF\n" + output + "EOF\ndone"
        let client = self.client(try program("fake/claude", script), environment: ["ANTHROPIC_API_KEY": "made-up"])
        var answers: Set<String> = []
        for _ in 1...2 {
            let reply = await collect(client.send(ModelRequest(text: "go", tier: .haiku)))
            XCTAssertNil(reply.error)
            XCTAssertEqual(reply.lines.first, "a")
            XCTAssertEqual(reply.lines.last?.hasSuffix(" unset 0"), true)
            answers.insert(reply.lines.last ?? "")
        }
        XCTAssertEqual(answers.count, 1, "both answers come from the same process")
        client.shutdown()
    }

    func testRealProcessThatExitsIsReportedWithItsCode() async throws {
        let client = self.client(try program("fake/claude", "exit 7"))
        let reply = await collect(client.send(ModelRequest(text: "go", tier: .haiku)))
        XCTAssertEqual(reply.lines, [])
        XCTAssertEqual(reply.error as? BrainError, .endedAtOnce(code: 7))
    }

    private final class ExitCode: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Int32?
        var value: Int32? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Starts a script directly and reports its exit through an expectation.
    private func start(_ script: String, onOutput: @escaping @Sendable (Data) -> Void = { _ in }, code: ExitCode = ExitCode()) throws
        -> (process: LocalProcess, exited: XCTestExpectation) {
        let exited = expectation(description: "exit reported once")
        let process = try LocalProcess(
            program: try program("direct/claude", script), arguments: [], environment: ["PATH": "/usr/bin:/bin"],
            folder: folder, onOutput: onOutput, onExit: {
                code.value = $0
                exited.fulfill()
            }
        )
        return (process, exited)
    }

    func testStoppingARealProcess() async throws {
        let ready = expectation(description: "ready")
        let code = ExitCode()
        // Does not read its input, so only the signal can end it.
        let (process, exited) = try start("echo ready\nexec sleep 60", onOutput: { _ in ready.fulfill() }, code: code)
        await fulfillment(of: [ready], timeout: 20)
        process.terminate()
        await fulfillment(of: [exited], timeout: 20)
        XCTAssertEqual(code.value, SIGTERM, "asked to stop, not forced")
    }

    func testProcessThatIgnoresTheRequestIsForcedToEnd() async throws {
        let ready = expectation(description: "ready")
        let (process, exited) = try start("trap '' TERM\necho ready\nwhile :; do :; done", onOutput: { _ in ready.fulfill() })
        await fulfillment(of: [ready], timeout: 20)
        process.terminate()
        process.waitForExit(seconds: 0.1)
        await fulfillment(of: [exited], timeout: 20)
    }

    func testWritingToAProcessThatHasGoneDoesNotEndTheApp() async throws {
        let (process, exited) = try start("exit 0")
        await fulfillment(of: [exited], timeout: 20)
        process.write(Data("hello\n".utf8))
        process.write(Data("hello\n".utf8))
        process.terminate()
        process.write(Data("ignored\n".utf8))
    }

    func testClosedInputIsReportedWhileTheProcessLives() async throws {
        let ready = expectation(description: "ready")
        let (process, exited) = try start("exec 0<&-\necho ready\nexec sleep 60", onOutput: { _ in ready.fulfill() })
        await fulfillment(of: [ready], timeout: 20)
        process.write(Data("hello\n".utf8))
        await fulfillment(of: [exited], timeout: 20)
        process.terminate()
        process.waitForExit(seconds: 10)
    }

    func testMissingAndUnusableProgramsAreReported() async throws {
        let request = ModelRequest(text: "go", tier: .haiku)
        let missing = await collect(client(folder.appendingPathComponent("none")).send(request))
        XCTAssertEqual(missing.error as? BrainError, .badClaudePath(.missing))

        let broken = try program("fake/claude")
        try Data("#!/no/such/shell\n".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
        let unusable = await collect(client(broken).send(request))
        XCTAssertEqual(unusable.error as? BrainError, .launchFailed)

        let launcher = ClaudeLauncher(
            userPath: try program("good/claude").path,
            home: folder,
            environment: [:],
            temporaryFolder: folder.appendingPathComponent("not-there")
        )
        let reply = await collect(ClaudeClient(launcher: launcher).send(request))
        XCTAssertEqual(reply.error as? BrainError, .folderUnavailable)
    }
}
