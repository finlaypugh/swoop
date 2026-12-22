import Foundation
import SwoopShared

/// A running `claude` process, or a stand-in for one in tests.
protocol BrainProcess: AnyObject, Sendable {
    /// Queues bytes for the process's input. Must not block.
    func write(_ data: Data)
    /// Stops the process.
    func terminate()
}

/// Starts processes. `onOutput` calls for one process must arrive one at a time and in order.
protocol ProcessLaunching: Sendable {
    func launch(
        tier: ModelTier,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) throws -> BrainProcess
}

/// How to run `claude`: where it is, its arguments and its environment.
enum ClaudeCommand {
    /// Arguments for a streaming process with no tools, add-ons, settings files or saved sessions.
    static func arguments(tier: ModelTier) -> [String] {
        [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--model", tier.rawValue,
            "--effort", tier.effort,
            "--system-prompt", CommandProtocol.systemPrompt,
            "--tools", "",
            "--strict-mcp-config",
            "--mcp-config", "{\"mcpServers\":{}}",
            "--setting-sources", "",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--no-chrome",
        ]
    }

    /// The only variables passed on. Everything else is dropped by name, so API keys and tokens never reach
    /// `claude` and it uses the user's own sign-in.
    static let keptVariables: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
        "CLAUDE_CONFIG_DIR",
        "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
        "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE",
    ]

    /// The kept variables of this app, plus its search path.
    static func inherited() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { keptVariables.contains($0.key) || $0.key == "PATH" }
    }

    static func environment(from base: [String: String], executable: URL) -> [String: String] {
        var environment = base.filter { keptVariables.contains($0.key) }
        // An app started from Finder has a minimal PATH, and some installs of claude need to find node.
        let folders = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        environment["PATH"] = (folders + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        environment["CLAUDE_CODE_SAFE_MODE"] = "1"
        environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        return environment
    }

    /// Finds the program. A path given by the user is used alone, with no silent fallback to another copy.
    static func locate(userPath: String?, home: URL, searchPath: String?, system: [String] = ClaudeCommand.systemFolders) -> URL? {
        if let userPath, !userPath.isEmpty {
            let path = userPath.hasPrefix("~/") ? home.appendingPathComponent(String(userPath.dropFirst(2))).path : userPath
            return isProgram(path) ? URL(fileURLWithPath: path) : nil
        }
        let personal = [".local/bin", ".npm-global/bin", ".bun/bin", ".volta/bin", "bin"]
            .map { home.appendingPathComponent($0).path }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { nvm.appendingPathComponent($0).appendingPathComponent("bin").path }
        let listed = (searchPath ?? "").split(separator: ":").map(String.init)
        return (personal + system + versions + listed)
            .map { $0 + "/claude" }
            .first(where: isProgram)
            .map { URL(fileURLWithPath: $0) }
    }

    static let systemFolders = ["/opt/homebrew/bin", "/usr/local/bin"]

    private static func isProgram(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.hasPrefix("/")
            && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            && !isFolder.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
}

/// Starts the real `claude` program in an empty folder.
struct ClaudeLauncher: ProcessLaunching {
    var userPath: String?
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var environment: [String: String] = ClaudeCommand.inherited()
    var temporaryFolder: URL = FileManager.default.temporaryDirectory

    func launch(
        tier: ModelTier,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) throws -> BrainProcess {
        guard let program = ClaudeCommand.locate(userPath: userPath, home: home, searchPath: environment["PATH"]) else {
            throw BrainError.claudeNotFound
        }
        do {
            return try LocalProcess(
                program: program,
                arguments: ClaudeCommand.arguments(tier: tier),
                environment: ClaudeCommand.environment(from: environment, executable: program),
                folder: emptyFolder(),
                onOutput: onOutput,
                onExit: onExit
            )
        } catch {
            throw BrainError.launchFailed
        }
    }

    /// One reused folder, so `claude` does not see a new project each time. If anything is in it, a new one is made.
    func emptyFolder() throws -> URL {
        let files = FileManager.default
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        let shared = temporaryFolder.appendingPathComponent("swoop-empty", isDirectory: true)
        try? files.createDirectory(at: shared, withIntermediateDirectories: false, attributes: attributes)
        if let contents = try? files.contentsOfDirectory(atPath: shared.path), contents.isEmpty { return shared }
        let unique = temporaryFolder.appendingPathComponent("swoop-empty-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: unique, withIntermediateDirectories: false, attributes: attributes)
        return unique
    }
}

/// Thin wrapper around `Process`. Error output is discarded unread.
final class LocalProcess: BrainProcess, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let writeQueue = DispatchQueue(label: "swoop.brain.write")
    /// Used only on `writeQueue`.
    private var isClosed = false

    init(
        program: URL,
        arguments: [String],
        environment: [String: String],
        folder: URL,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable () -> Void
    ) throws {
        let output = Pipe()
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Writing to a process that has gone must be an error, not a signal that ends the app.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw BrainError.launchFailed
        }

        let reader = output.fileHandleForReading
        reader.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                onExit()
            } else {
                onOutput(data)
            }
        }
        // Normally the end of the output reports the exit. This covers output held open by something else.
        process.terminationHandler = { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { onExit() }
        }
        do {
            try process.run()
        } catch {
            reader.readabilityHandler = nil
            throw error
        }
    }

    func write(_ data: Data) {
        let handle = input.fileHandleForWriting
        // A failed write means the process has gone, which is reported by `onExit`.
        writeQueue.async {
            if !self.isClosed { try? handle.write(contentsOf: data) }
        }
    }

    func terminate() {
        let process = self.process
        let handle = input.fileHandleForWriting
        if process.isRunning { process.terminate() }
        writeQueue.async {
            if !self.isClosed { try? handle.close() }
            self.isClosed = true
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
