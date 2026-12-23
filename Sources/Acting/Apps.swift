import AppKit
import os
import SwoopShared

/// Opens and politely quits apps. `start` is asked right before anything happens and `check` again and again while
/// waiting for the result. Both throw when the action must end.
protocol AppControlling: Sendable {
    func open(
        named name: String, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws
    func quit(
        named name: String, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws
    /// Opens one of the fixed websites in the browser in front, or else in the default one.
    func visit(
        _ site: Website, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws
}

extension AppControlling {
    func visit(
        _ site: Website, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws {
        throw ActingError.appRefused(site.name)
    }
}

/// What is installed, for telling an app's name from other words.
public enum InstalledApps {
    /// Whether there is an app of this name, or one that a known alias stands for. A part of a name does not count.
    public static func has(_ name: String) async -> Bool {
        guard let clean = AppLocator.cleanName(name) else { return false }
        return (try? await AppLocator.locate(clean, allowsPartial: false)) != nil
    }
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

    /// Other names people use for an app. The key is in lower case.
    static let aliases = [
        "chrome": "Google Chrome", "word": "Microsoft Word", "excel": "Microsoft Excel",
        "powerpoint": "Microsoft PowerPoint", "outlook": "Microsoft Outlook", "teams": "Microsoft Teams",
        "edge": "Microsoft Edge", "vs code": "Visual Studio Code", "vscode": "Visual Studio Code",
    ]

    /// First the exact name, then the app a known alias stands for, then the one app whose name has these whole words.
    ///
    /// Looks for the file of the exact name and then of the alias first, since a listing may leave out Safari. Only then
    /// are the folders and their subfolders listed, for the file name and then the name in the user's language. `listing`
    /// returns nil for what is not a readable folder.
    static func find(
        _ name: String, in directories: [String],
        exists: (String) -> Bool = { _ in false },
        displayName: (String) -> String? = { _ in nil },
        allowsPartial: Bool = true,
        listing: (String) -> [String]?
    ) -> String? {
        var listed: [String]?
        func bundles() -> [String] {
            if let listed { return listed }
            var found: [String] = []
            for directory in directories {
                var folders: [String] = []
                for item in listing(directory) ?? [] {
                    if isBundle(item) { found.append(directory + "/" + item) } else { folders.append(item) }
                }
                for folder in folders {
                    let path = directory + "/" + folder
                    found += (listing(path) ?? []).filter(isBundle).map { path + "/" + $0 }
                }
            }
            listed = found
            return found
        }
        let names = [name] + (aliases[name.lowercased()].map { [$0] } ?? [])
        // Looking for a file costs far less than listing every folder, so that comes first, for every name.
        for wanted in names {
            for directory in directories where exists(directory + "/" + wanted + ".app") {
                return directory + "/" + wanted + ".app"
            }
        }
        for wanted in names {
            let exact = bundles().first { isSame(fileName($0), wanted) }
                ?? bundles().first { path in displayName(path).map { isSame(withoutSuffix($0), wanted) } ?? false }
            if let exact { return exact }
        }
        return allowsPartial ? onlyPartial(name, among: bundles()) : nil
    }

    /// The app whose name ends with these whole words, as "Google Chrome" does with "Chrome". Nil when none does, and
    /// when apps with different names do. The system's own helpers are left out.
    private static func onlyPartial(_ name: String, among bundles: [String]) -> String? {
        let wanted = words(name)
        // Never an uninstaller or the like by a part of its name.
        let unwanted: Set<String> = ["uninstall", "uninstaller", "installer", "remover", "updater"]
        guard !wanted.isEmpty, unwanted.isDisjoint(with: wanted) else { return nil }
        let matches = bundles.filter { path in
            let all = words(fileName(path))
            guard !path.contains("/CoreServices/"), all.count > wanted.count else { return false }
            return Array(all.suffix(wanted.count)) == wanted
        }
        guard Set(matches.map { fileName($0).lowercased() }).count == 1 else { return nil }
        return matches.first
    }

    private static func words(_ name: String) -> [String] {
        name.lowercased().split(separator: " ").map(String.init)
    }

    private static func fileName(_ path: String) -> String {
        withoutSuffix((path as NSString).lastPathComponent)
    }

    private static func isBundle(_ item: String) -> Bool { item.lowercased().hasSuffix(".app") }

    /// Searches the real disk.
    static func locate(_ name: String, allowsPartial: Bool = true) async throws -> String? {
        let files = FileManager.default
        let found = find(
            name, in: standardDirectories,
            exists: { files.fileExists(atPath: $0) },
            displayName: { files.displayName(atPath: $0) },
            allowsPartial: allowsPartial,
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

/// App control through the given system calls. None has a default, so that no test uses a real one by accident.
struct WorkspaceApps: AppControlling {
    typealias LaunchResult = Result<Int32, any Error>

    static let launchInterval = 0.03
    static let quitInterval = 0.1
    /// How often to look for the end of a launch (30 seconds in all), for an opened app in front (5), and for the end of
    /// an app that was asked to quit (2). A launch may wait for a question to the user.
    static let launchPolls = 1000
    static let openPolls = 167
    static let quitPolls = 20

    var locate: @Sendable (String) async throws -> String?
    var running: @MainActor @Sendable () -> [RunningApp]
    /// Returns at once and reports the process later. Cannot be taken back.
    var launch: @MainActor @Sendable (URL, @escaping @Sendable (LaunchResult) -> Void) -> Void
    var front: @MainActor @Sendable () -> Int32?
    var sleep: @Sendable (Double) async throws -> Void

    /// The real thing.
    static let live = WorkspaceApps(
        locate: { try await AppLocator.locate($0) },
        running: { WorkspaceApps.systemApps() },
        launch: { WorkspaceApps.systemLaunch($0, done: $1) },
        front: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        sleep: { try await Task.sleep(for: .seconds($0)) },
        browse: { WorkspaceApps.systemBrowse($0, in: $1, done: $2) },
        frontBrowser: { WorkspaceApps.systemFrontBrowser() })

    /// Like `launch`, for a web address and the browser to use, nil for the default one. Fails unless given, so that no
    /// test opens a browser by accident.
    var browse: @MainActor @Sendable (URL, URL?, @escaping @Sendable (LaunchResult) -> Void) -> Void = { _, _, done in
        done(.failure(CocoaError(.featureUnsupported)))
    }
    /// The app in front, when it is a known browser.
    var frontBrowser: @MainActor @Sendable () -> URL? = { nil }

    private static let browsers = [
        "com.apple.Safari", "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.mozilla.firefox", "company.thebrowser.Browser",
    ]

    /// A browser itself or one of its release channels, not a website installed as an app of its own.
    static func isBrowser(_ bundleID: String) -> Bool {
        !bundleID.contains(".app.") && browsers.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    @MainActor
    func open(
        named name: String, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws {
        guard let clean = AppLocator.cleanName(name) else { throw ActingError.appNotFound(name) }
        let url: URL
        do {
            guard let path = try await locate(clean) else { throw ActingError.appNotFound(clean) }
            url = URL(fileURLWithPath: path)
        } catch {
            guard let known = running().first(where: { $0.isCalled(clean) })?.bundleURL else { throw error }
            url = known
        }
        let outcome = OSAllocatedUnfairLock<LaunchResult?>(initialState: nil)
        try start()
        launch(url) { result in outcome.withLock { $0 = result } }
        guard let result = try await poll(Self.launchPolls, check, for: { outcome.withLock { $0 } }) else {
            throw ActingError.appTooSlow(clean)
        }
        guard case .success(let processID) = result else { throw ActingError.appRefused(clean) }
        // Whatever comes next is meant for this app, so it must be in front.
        if try await poll(Self.openPolls, check, for: { front() == processID ? true : nil }) == true { return }
        throw ActingError.appNotInFront(clean)
    }

    @MainActor
    func visit(
        _ site: Website, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws {
        guard let url = URL(string: site.address), url.scheme == "https" else {
            throw ActingError.appRefused(site.name)
        }
        let outcome = OSAllocatedUnfairLock<LaunchResult?>(initialState: nil)
        let browser = frontBrowser()
        try start()
        browse(url, browser) { result in outcome.withLock { $0 = result } }
        guard let result = try await poll(Self.launchPolls, check, for: { outcome.withLock { $0 } }) else {
            throw ActingError.appTooSlow(site.name)
        }
        guard case .success(let processID) = result else { throw ActingError.appRefused(site.name) }
        if try await poll(Self.openPolls, check, for: { front() == processID ? true : nil }) == true { return }
        throw ActingError.appNotInFront(site.name)
    }

    @MainActor
    func quit(
        named name: String, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws {
        guard let clean = AppLocator.cleanName(name) else { throw ActingError.appNotFound(name) }
        let matches = running().filter { $0.isCalled(clean) }
        if matches.contains(where: { $0.processID == SwoopWindows.ownProcessID }) {
            throw ActingError.invalidAction("Swoop does not quit itself")
        }
        if matches.isEmpty { throw ActingError.appNotRunning(clean) }
        try start()
        // Polite only: the app may ask to save, or refuse. Never forced.
        var isRefused = false
        for app in matches {
            let isAccepted = app.terminate()
            if !isAccepted { isRefused = true }
        }
        let isDone = try await poll(Self.quitPolls, every: Self.quitInterval, check, for: {
            matches.allSatisfy { $0.isTerminated() } ? true : nil
        })
        if isDone == true { return }
        throw isRefused ? ActingError.appRefused(clean) : ActingError.appStillRunning(clean)
    }

    /// Looks for a value until there is one, a last time after the last pause.
    @MainActor
    private func poll<Value: Sendable>(
        _ times: Int, every interval: Double = WorkspaceApps.launchInterval, _ check: @Sendable () throws -> Void,
        for value: @MainActor () -> Value?
    ) async throws -> Value? {
        for _ in 0..<times {
            try check()
            if let found = value() { return found }
            try await sleep(interval)
        }
        try check()
        return value()
    }

    /// Only apps with a Dock icon, and Swoop itself: never a helper of the system that happens to have the same name.
    @MainActor
    private static func systemApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular || $0.processIdentifier == SwoopWindows.ownProcessID
        }.map { app in
            RunningApp(
                processID: app.processIdentifier, name: app.localizedName, bundleURL: app.bundleURL,
                terminate: { app.terminate() }, isTerminated: { app.isTerminated })
        }
    }

    @MainActor
    private static func systemFrontBrowser() -> URL? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundleID = app.bundleIdentifier,
              isBrowser(bundleID) else { return nil }
        return app.bundleURL
    }

    @MainActor
    private static func systemBrowse(_ url: URL, in browser: URL?, done: @escaping @Sendable (LaunchResult) -> Void) {
        let finish: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { app, error in
            if let app {
                done(.success(app.processIdentifier))
            } else {
                done(.failure(error ?? CocoaError(.fileNoSuchFile)))
            }
        }
        let configuration = NSWorkspace.OpenConfiguration()
        if let browser {
            NSWorkspace.shared.open(
                [url], withApplicationAt: browser, configuration: configuration, completionHandler: finish)
        } else {
            NSWorkspace.shared.open(url, configuration: configuration, completionHandler: finish)
        }
    }

    @MainActor
    private static func systemLaunch(_ url: URL, done: @escaping @Sendable (LaunchResult) -> Void) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { app, error in
            if let app {
                done(.success(app.processIdentifier))
            } else {
                done(.failure(error ?? CocoaError(.fileNoSuchFile)))
            }
        }
    }
}
