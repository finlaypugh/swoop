import SwoopShared
import XCTest
@testable import SwoopBrain

/// Runs small shell scripts in place of `claude`. Nothing here contacts a model.
final class ClaudeLauncherTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("swoop-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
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
        for flag in ["-p", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence", "--no-chrome"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        XCTAssertFalse(arguments.contains { $0.contains("dangerously") })
    }

    func testKeysAndTokensAreNotPassedOn() {
        let environment = ClaudeCommand.environment(from: [
            "HOME": "/Users/example", "PATH": "/somewhere", "ANTHROPIC_API_KEY": "made-up", "ANTHROPIC_AUTH_TOKEN": "made-up",
            "ANTHROPIC_BASE_URL": "made-up", "CLAUDE_CODE_OAUTH_TOKEN": "made-up", "CLAUDE_CODE_USE_BEDROCK": "1",
            "AWS_SECRET_ACCESS_KEY": "made-up", "OTHER": "made-up",
        ], executable: URL(fileURLWithPath: "/opt/example/claude"))
        XCTAssertEqual(
            Set(environment.keys),
            ["HOME", "PATH", "CLAUDE_CODE_SAFE_MODE", "CLAUDE_CODE_DISABLE_AUTO_MEMORY"]
        )
        XCTAssertEqual(environment["PATH"]?.hasPrefix("/opt/example:"), true)
        XCTAssertTrue(ClaudeCommand.inherited().keys.allSatisfy { $0 == "PATH" || ClaudeCommand.keptVariables.contains($0) })
    }

    func testFindsTheProgram() throws {
        func locate(_ userPath: String? = nil, searchPath: String? = nil) -> String? {
            ClaudeCommand.locate(userPath: userPath, home: folder, searchPath: searchPath, system: [])?.path
        }
        XCTAssertNil(locate())
        let listed = try program("listed/claude")
        XCTAssertEqual(locate(searchPath: "relative:\(listed.deletingLastPathComponent().path)"), listed.path)
        _ = try program(".nvm/versions/node/v9.0.0/bin/claude")
        let newest = try program(".nvm/versions/node/v20.0.0/bin/claude")
        XCTAssertEqual(locate(), newest.path)
        let personal = try program(".local/bin/claude")
        XCTAssertEqual(locate(""), personal.path)
        XCTAssertEqual(locate("~/listed/claude"), listed.path)
        XCTAssertNil(locate("/no/such/claude"), "a wrong path is not replaced by another copy")
        XCTAssertNil(locate(folder.path), "a folder is not a program")
    }

    func testFolderIsEmpty() throws {
        let launcher = ClaudeLauncher(home: folder, environment: [:], temporaryFolder: folder)
        let first = try launcher.emptyFolder()
        XCTAssertEqual(try launcher.emptyFolder(), first)
        try Data().write(to: first.appendingPathComponent("CLAUDE.md"))
        let second = try launcher.emptyFolder()
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: second.path), [])
    }

    func testRealProcessAnswersTwice() async throws {
        // The second line reports whether the key got through, and how many files are in the working folder.
        let probe = "${ANTHROPIC_API_KEY-unset} $(ls -A | wc -l | tr -d ' ')"
        let output = (Fixture.start + Fixture.delta("a\nPROBE") + Fixture.blockStop + Fixture.result())
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "PROBE", with: probe)
        let script = "while IFS= read -r line; do\ncat <<EOF\n" + output + "EOF\ndone"
        let client = self.client(try program("fake/claude", script), environment: ["ANTHROPIC_API_KEY": "made-up"])
        for _ in 1...2 {
            let reply = await collect(client.send(ModelRequest(text: "go", tier: .haiku)))
            XCTAssertEqual(reply.lines, ["a", "unset 0"])
            XCTAssertNil(reply.error)
        }
        client.shutdown()
    }

    func testRealProcessThatExitsIsReported() async throws {
        let client = self.client(try program("fake/claude"))
        let reply = await collect(client.send(ModelRequest(text: "go", tier: .haiku)))
        XCTAssertEqual(reply.lines, [])
        XCTAssertEqual(reply.error as? BrainError, .processExited)
    }

    func testMissingAndUnusableProgramsAreReported() async throws {
        let missing = await collect(client(folder.appendingPathComponent("none")).send(ModelRequest(text: "go", tier: .haiku)))
        XCTAssertEqual(missing.error as? BrainError, .claudeNotFound)

        let launcher = ClaudeLauncher(
            userPath: try program("fake/claude").path,
            home: folder,
            environment: [:],
            temporaryFolder: folder.appendingPathComponent("not-there")
        )
        let reply = await collect(ClaudeClient(launcher: launcher).send(ModelRequest(text: "go", tier: .haiku)))
        XCTAssertEqual(reply.error as? BrainError, .launchFailed)
    }
}
