import AppKit

/// Gets the newest Swoop from the folder it was built in. Nothing is downloaded or built until the user says so.
@MainActor
final class Updater {
    private let folder: String
    private var isBusy = false

    private init(folder: String) {
        self.folder = folder
    }

    /// Nil when this copy does not know its source folder, or the folder is no longer there.
    static func bundled() -> Updater? {
        guard let folder = Bundle.main.object(forInfoDictionaryKey: "SwoopSourceFolder") as? String,
              FileManager.default.fileExists(atPath: folder + "/scripts/update.sh")
        else { return nil }
        return Updater(folder: folder)
    }

    var title: String { isBusy ? "Updating Swoop..." : "Update Swoop..." }

    func start() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            await update()
            isBusy = false
        }
    }

    private func update() async {
        let check = await Self.run("check", in: folder)
        guard check.status == 0 else {
            _ = ask("Swoop could not look for updates.", Self.end(of: check.output), button: "OK")
            return
        }
        let changes = check.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !changes.isEmpty else {
            _ = ask("Swoop is up to date.", "", button: "OK")
            return
        }
        let text = changes + "\n\nBuilding takes a few minutes. Swoop opens again when it is done."
        guard ask("Install the update?", text, button: "Update") else { return }
        // A successful install ends this copy of Swoop, so coming back here means it did not finish.
        let install = await Self.run("install", in: folder)
        if install.status != 0 {
            _ = ask("The update did not finish.", Self.end(of: install.output), button: "OK")
        }
    }

    /// True if the button was chosen.
    private func ask(_ title: String, _ text: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        if button != "OK" { alert.addButton(withTitle: "Not now") }
        NSApplication.shared.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func end(of output: String) -> String {
        output.split(separator: "\n").suffix(8).joined(separator: "\n")
    }

    /// Output goes to a file: a pipe that nobody reads would stop a long build.
    private nonisolated static func run(_ command: String, in folder: String) async -> (status: Int32, output: String) {
        await withCheckedContinuation { done in
            let log = FileManager.default.temporaryDirectory.appendingPathComponent("swoop-update.log")
            _ = FileManager.default.createFile(atPath: log.path, contents: nil)
            do {
                let handle = try FileHandle(forWritingTo: log)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = ["scripts/update.sh", command]
                process.currentDirectoryURL = URL(fileURLWithPath: folder)
                process.standardOutput = handle
                process.standardError = handle
                process.terminationHandler = { ended in
                    let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                    done.resume(returning: (ended.terminationStatus, output))
                }
                try process.run()
            } catch {
                done.resume(returning: (1, error.localizedDescription))
            }
        }
    }
}
