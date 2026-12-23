import Foundation
import SwoopShared

/// A running `claude` process, or a stand-in for one in tests.
protocol BrainProcess: AnyObject, Sendable {
    /// Queues bytes for the process's input. Must not block. A failure is reported as an exit.
    func write(_ data: Data)
    /// Asks the process to stop. Must not block.
    func terminate()
    /// Waits for a process that was asked to stop, and forces it to end if it takes longer.
    func waitForExit(seconds: Double)
}

/// Starts processes. `onOutput` calls for one process must arrive one at a time and in order.
/// `onExit` is called once, with the exit code if known. Neither may be called while the launcher holds a lock.
protocol ProcessLaunching: Sendable {
    func launch(
        tier: ModelTier,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32?) -> Void
    ) throws -> BrainProcess
}

/// How to run `claude`: where it is, its arguments and its environment.
enum ClaudeCommand {
    /// Arguments for a streaming process with no tools, add-ons or saved sessions, and none of the user's or project's
    /// settings files. Settings managed by an organisation still apply; `StreamParser` checks what came of them.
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

    /// The only variables passed on, besides the search path. Everything else is dropped by name, so API keys and
    /// tokens never reach `claude` and it uses the user's own sign-in. A proxy address can hold a name and password of
    /// its own: it is passed on because `claude` may need it to connect, and is never stored or shown.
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
        var folders = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        folders += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        folders += searchFolders(base["PATH"]).filter { !folders.contains($0) }
        environment["PATH"] = folders.joined(separator: ":")
        environment["CLAUDE_CODE_SAFE_MODE"] = "1"
        environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        // A second, unstreamed attempt could repeat commands that have already run.
        environment["CLAUDE_CODE_DISABLE_NONSTREAMING_FALLBACK"] = "1"
        return environment
    }

    /// Finds the program. A path given by the user is used alone, with no silent fallback to another copy.
    static func locate(
        userPath: String?,
        home: URL,
        searchPath: String?,
        system: [String] = ClaudeCommand.systemFolders
    ) throws -> URL {
        if let userPath, !userPath.isEmpty {
            let path = userPath.hasPrefix("~/") ? home.appendingPathComponent(String(userPath.dropFirst(2))).path : userPath
            if let problem = check(path) { throw BrainError.badClaudePath(problem) }
            return URL(fileURLWithPath: path)
        }
        // The old install inside ~/.claude is left out on purpose: Swoop never looks in that folder.
        let personal = [
            ".local/bin", ".npm-global/bin", ".bun/bin", ".volta/bin", "bin",
            "Library/pnpm", ".local/share/pnpm", ".asdf/shims", ".local/share/mise/shims",
        ].map { home.appendingPathComponent($0).path }
        let versions = versionFolders(in: home, ".nvm/versions/node", "bin")
            + versionFolders(in: home, "Library/Application Support/fnm/node-versions", "installation/bin")
            + versionFolders(in: home, ".local/share/fnm/node-versions", "installation/bin")
        let candidates = (personal + system + versions + searchFolders(searchPath)).map { $0 + "/claude" }
        guard let found = candidates.first(where: { check($0) == nil }) else { throw BrainError.claudeNotFound }
        return URL(fileURLWithPath: found)
    }

    static let systemFolders = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// Folders of installed node versions, newest first.
    private static func versionFolders(in home: URL, _ parent: String, _ inner: String) -> [String] {
        let folder = home.appendingPathComponent(parent)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { folder.appendingPathComponent($0).appendingPathComponent(inner).path }
    }

    private static func searchFolders(_ path: String?) -> [String] {
        (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    private static func check(_ path: String) -> PathProblem? {
        guard path.hasPrefix("/") else { return .notAbsolute }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return .missing }
        if isFolder.boolValue { return .isFolder }
        return FileManager.default.isExecutableFile(atPath: path) ? nil : .notExecutable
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
        onExit: @escaping @Sendable (Int32?) -> Void
    ) throws -> BrainProcess {
        let program = try ClaudeCommand.locate(userPath: userPath, home: home, searchPath: environment["PATH"])
        let folder = try emptyFolder()
        do {
            return try LocalProcess(
                program: program,
                arguments: ClaudeCommand.arguments(tier: tier),
                environment: ClaudeCommand.environment(from: environment, executable: program),
                folder: folder,
                onOutput: onOutput,
                onExit: onExit
            )
        } catch {
            throw BrainError.launchFailed
        }
    }

    /// One reused folder, so `claude` does not see a new project each time. Anything left in it is removed. If it is a
    /// link or belongs to someone else, nothing is started.
    func emptyFolder() throws -> URL {
        let files = FileManager.default
        let folder = temporaryFolder.appendingPathComponent("swoop-empty", isDirectory: true)
        do {
            if (try? files.attributesOfItem(atPath: folder.path)) == nil {
                let mode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
                try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: mode)
            }
            // Describes a link itself, not what it points to.
            let found = try files.attributesOfItem(atPath: folder.path)
            guard found[.type] as? FileAttributeType == .typeDirectory,
                  (found[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
                throw BrainError.folderUnavailable
            }
            for name in try files.contentsOfDirectory(atPath: folder.path) {
                try files.removeItem(at: folder.appendingPathComponent(name))
            }
        } catch {
            throw BrainError.folderUnavailable
        }
        return folder
    }
}

/// Reports the end of a process once: when its output has ended and its exit code is known, or a second after the first
/// sign of the end if the rest does not follow.
private final class ExitReport: @unchecked Sendable {
    private let lock = NSLock()
    private let onExit: @Sendable (Int32?) -> Void
    private var isOutputOver = false
    private var code: Int32?
    private var isReported = false

    init(_ onExit: @escaping @Sendable (Int32?) -> Void) {
        self.onExit = onExit
    }

    func outputEnded() {
        lock.withLock { isOutputOver = true }
        report(force: false)
        reportSoon()
    }

    func ended(code: Int32) {
        lock.withLock { self.code = code }
        report(force: false)
        reportSoon()
    }

    /// Something is wrong with the process, so do not wait for more than a second.
    func reportSoon() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.report(force: true) }
    }

    private func report(force: Bool) {
        let (isDue, code): (Bool, Int32?) = lock.withLock {
            guard !isReported, force || (isOutputOver && self.code != nil) else { return (false, nil) }
            isReported = true
            return (true, self.code)
        }
        if isDue { onExit(code) }
    }
}

/// Thin wrapper around `Process`. Error output is discarded unread.
final class LocalProcess: BrainProcess, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let writeQueue = DispatchQueue(label: "swoop.brain.write")
    /// Used only on `writeQueue`.
    private var isClosed = false
    private let hasEnded = DispatchSemaphore(value: 0)
    private let exit: ExitReport

    init(
        program: URL,
        arguments: [String],
        environment: [String: String],
        folder: URL,
        onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Int32?) -> Void
    ) throws {
        let exit = ExitReport(onExit)
        self.exit = exit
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
            // Plain `read`: the `FileHandle` calls either raise exceptions Swift cannot catch or wait for a full buffer.
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let count = read(handle.fileDescriptor, &buffer, buffer.count)
            if count > 0 {
                onOutput(Data(buffer[0..<count]))
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                handle.readabilityHandler = nil
                exit.outputEnded()
            }
        }
        let hasEnded = self.hasEnded
        process.terminationHandler = { ended in
            hasEnded.signal()
            exit.ended(code: ended.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            reader.readabilityHandler = nil
            throw error
        }
    }

    func write(_ data: Data) {
        writeQueue.async {
            guard !self.isClosed else { return }
            do {
                try self.input.fileHandleForWriting.write(contentsOf: data)
            } catch {
                self.exit.reportSoon()
            }
        }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
        writeQueue.async {
            if !self.isClosed { try? self.input.fileHandleForWriting.close() }
            self.isClosed = true
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { self.forceEnd() }
    }

    func waitForExit(seconds: Double) {
        if hasEnded.wait(timeout: .now() + seconds) == .timedOut {
            forceEnd()
        } else {
            hasEnded.signal() // Let a later wait return at once.
        }
    }

    private func forceEnd() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}
