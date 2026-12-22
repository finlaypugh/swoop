import AppKit

/// Opens and politely quits apps. `check` throws when the action must end; it is asked again and again while waiting.
protocol AppControlling: Sendable {
    func open(named name: String, check: @escaping @Sendable () throws -> Void) async throws
    func quit(named name: String, check: @escaping @Sendable () throws -> Void) async throws
}

/// Finds an app bundle by name in the usual folders.
enum AppLocator {
    static var standardDirectories: [String] {
        [
            "/Applications",
            "/System/Applications",
            // Where recent versions of macOS really keep Safari.
            "/System/Cryptexes/App/System/Applications",
            "/Applications/Utilities",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices",
            NSHomeDirectory() + "/Applications",
        ]
    }

    /// A plain app name, or nil for anything that looks like a path.
    static func cleanName(_ raw: String) -> String? {
        let name = withoutSuffix(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else { return nil }
        return name
    }

    static func withoutSuffix(_ name: String) -> String {
        name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func isSame(_ one: String, _ other: String) -> Bool {
        one.compare(other, options: .caseInsensitive) == .orderedSame
    }

    /// Looks for the file first, since a listing may leave out Safari, then for the file name in each folder and its
    /// subfolders, then for the name in the user's language. `listing` returns nil for what is not a readable folder.
    static func find(
        _ name: String, in directories: [String],
        exists: (String) -> Bool = { _ in false },
        displayName: (String) -> String? = { _ in nil },
        listing: (String) -> [String]?
    ) -> String? {
        for directory in directories where exists(directory + "/" + name + ".app") {
            return directory + "/" + name + ".app"
        }
        var bundles: [String] = []
        for directory in directories {
            var folders: [String] = []
            for item in listing(directory) ?? [] {
                if isBundle(item) { bundles.append(directory + "/" + item) } else { folders.append(item) }
            }
            for folder in folders {
                let path = directory + "/" + folder
                bundles += (listing(path) ?? []).filter(isBundle).map { path + "/" + $0 }
            }
        }
        return bundles.first { isSame(withoutSuffix(($0 as NSString).lastPathComponent), name) }
            ?? bundles.first { path in displayName(path).map { isSame(withoutSuffix($0), name) } ?? false }
    }

    private static func isBundle(_ item: String) -> Bool { item.lowercased().hasSuffix(".app") }

    /// Searches the real disk.
    static func locate(_ name: String) async throws -> String? {
        let files = FileManager.default
        let found = find(
            name, in: standardDirectories,
            exists: { files.fileExists(atPath: $0) },
            displayName: { files.displayName(atPath: $0) },
            listing: { try? files.contentsOfDirectory(atPath: $0) })
        if let found { return found }
        for directory in standardDirectories where files.fileExists(atPath: directory) {
            if !files.isReadableFile(atPath: directory) { throw ActingError.appFoldersUnreadable(name) }
        }
        return nil
    }
}

/// A running app, reduced to what is needed here.
struct RunningApp {
    var processID: Int32
    /// The name in the user's language.
    var name: String?
    var bundleURL: URL?
    var terminate: () -> Bool
    var isTerminated: () -> Bool

    /// Matches the same names as opening does.
    func isCalled(_ wanted: String) -> Bool {
        let fileName = bundleURL.map { AppLocator.withoutSuffix($0.lastPathComponent) }
        return [name, fileName].contains { $0.map { AppLocator.isSame($0, wanted) } ?? false }
    }
}

/// The real app control, through NSWorkspace. The parts that touch the system can be replaced in tests.
struct WorkspaceApps: AppControlling {
    static let pollInterval = 0.1
    /// How often to look for an opened app in front, and for the end of an app that was asked to quit.
    static let openPolls = 50
    static let quitPolls = 20

    var locate: @Sendable (String) async throws -> String? = { try await AppLocator.locate($0) }
    var running: @MainActor @Sendable () -> [RunningApp] = { WorkspaceApps.systemApps() }
    var launch: @MainActor @Sendable (URL) async throws -> Int32 = { try await WorkspaceApps.systemLaunch($0) }
    var front: @MainActor @Sendable () -> Int32? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    @MainActor
    func open(named name: String, check: @escaping @Sendable () throws -> Void) async throws {
        guard let clean = AppLocator.cleanName(name) else { throw ActingError.appNotFound(name) }
        let path = try await locate(clean)
        guard let url = path.map({ URL(fileURLWithPath: $0) })
            ?? running().first(where: { $0.isCalled(clean) })?.bundleURL
        else { throw ActingError.appNotFound(clean) }
        try check()
        let processID: Int32
        do {
            processID = try await launch(url)
        } catch {
            throw ActingError.appRefused(clean)
        }
        // Whatever comes next is meant for this app, so it must be in front.
        for _ in 0..<Self.openPolls {
            try check()
            if front() == processID { return }
            try await sleep(Self.pollInterval)
        }
        throw ActingError.appNotInFront(clean)
    }

    @MainActor
    func quit(named name: String, check: @escaping @Sendable () throws -> Void) async throws {
        guard let clean = AppLocator.cleanName(name) else { throw ActingError.appNotFound(name) }
        let matches = running().filter { $0.isCalled(clean) }
        if matches.contains(where: { $0.processID == SwoopWindows.ownProcessID }) {
            throw ActingError.invalidAction("Swoop does not quit itself")
        }
        if matches.isEmpty { throw ActingError.appNotRunning(clean) }
        try check()
        // Polite only: the app may ask to save, or refuse. Never forced.
        var isRefused = false
        for app in matches {
            let isAccepted = app.terminate()
            if !isAccepted { isRefused = true }
        }
        for _ in 0..<Self.quitPolls {
            if matches.allSatisfy({ $0.isTerminated() }) { return }
            try check()
            try await sleep(Self.pollInterval)
        }
        throw isRefused ? ActingError.appRefused(clean) : ActingError.appStillRunning(clean)
    }

    @MainActor
    private static func systemApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.map { app in
            RunningApp(
                processID: app.processIdentifier, name: app.localizedName, bundleURL: app.bundleURL,
                terminate: { app.terminate() }, isTerminated: { app.isTerminated })
        }
    }

    @MainActor
    private static func systemLaunch(_ url: URL) async throws -> Int32 {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32, Error>) in
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { app, error in
                if let app {
                    done.resume(returning: app.processIdentifier)
                } else {
                    done.resume(throwing: error ?? CocoaError(.fileNoSuchFile))
                }
            }
        }
    }
}
