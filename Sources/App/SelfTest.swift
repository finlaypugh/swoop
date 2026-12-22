import Foundation
import SwoopCore
import SwoopShared

/// Checks that the packaged app is put together correctly. Also a few checks that need no permission.
enum SelfTest {
    /// Info.plist entries without which macOS refuses the app a permission.
    static let requiredTexts = ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"]

    /// Returns what is wrong, or an empty list.
    static func problems(bundleID: String?, info: [String: Any]) -> [String] {
        var problems: [String] = []
        if bundleID != "app.swoop.Swoop" { problems.append("the bundle identifier is wrong or missing") }
        // Without it the app shows in the Dock instead of only in the menu bar.
        if info["LSUIElement"] as? Bool != true { problems.append("LSUIElement is not set") }
        for key in requiredTexts where (info[key] as? String ?? "").isEmpty {
            problems.append("\(key) is missing")
        }
        return problems
    }

    /// Checks that reading and judging commands works in the packaged app. Nothing is read from the screen or sent.
    static func moduleProblems() -> [String] {
        var problems: [String] = []
        var reader = ReplyReader()
        if reader.read(#"{"cmd":"done"}"#) != .command(.done(nil)) { problems.append("a reply could not be read") }
        if InstantCommands.action(for: "scroll down") == nil { problems.append("instant commands do not work") }
        let screen = ScreenSnapshot(isAccessibilityAvailable: false, isSecureInputActive: false, isComplete: false)
        if case .run = StepGate().check(instant: .type(text: "x"), now: screen) {
            problems.append("typing is allowed with no app known to be in front")
        }
        return problems
    }
}
