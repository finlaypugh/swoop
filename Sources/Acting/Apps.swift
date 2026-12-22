import AppKit

/// Opens and politely quits apps.
public protocol AppControlling: Sendable {
    func open(named name: String) async throws
    func quit(named name: String) async throws
}

/// Finds an app bundle by name in the usual folders.
enum AppLocator {
    static var standardDirectories: [String] {
        [
            "/Applications",
            "/System/Applications",
            "/Applications/Utilities",
            "/System/Applications/Utilities",
            "/System/Library/CoreServices",
            NSHomeDirectory() + "/Applications",
        ]
    }

    /// A plain app name, or nil for anything that looks like a path.
    static func cleanName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else { return nil }
        return name
    }

    static func find(_ name: String, in directories: [String], listing: (String) -> [String]) -> String? {
        let wanted = (name + ".app").lowercased()
        for directory in directories {
            if let match = listing(directory).first(where: { $0.lowercased() == wanted }) {
                return directory + "/" + match
            }
        }
        return nil
    }
}

/// The real app control, through NSWorkspace.
public struct WorkspaceApps: AppControlling {
    public init() {}

    public func open(named name: String) async throws {
        guard let clean = AppLocator.cleanName(name) else { throw ActingError.appNotFound(name) }
        let path = AppLocator.find(clean, in: AppLocator.standardDirectories) {
            (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? []
        }
        guard let url = path.map({ URL(fileURLWithPath: $0) }) ?? running(clean).first?.bundleURL else {
            throw ActingError.appNotFound(clean)
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    public func quit(named name: String) async throws {
        guard let clean = AppLocator.cleanName(name) else { throw ActingError.appNotFound(name) }
        let own = ProcessInfo.processInfo.processIdentifier
        let matches = running(clean).filter { $0.processIdentifier != own }
        if matches.isEmpty { throw ActingError.appNotRunning(clean) }
        // Polite only: the app may ask to save, or refuse. Never forced.
        for app in matches where !app.terminate() {
            throw ActingError.appRefused(clean)
        }
    }

    private func running(_ name: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }
    }
}
