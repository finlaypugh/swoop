import Foundation

/// Checks that the packaged app is put together correctly. The task that assembles the app adds checks of its modules.
enum SelfTest {
    /// Info.plist entries without which macOS refuses the app a permission or shows it in the Dock.
    static let requiredTexts = ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"]

    /// Returns what is wrong, or an empty list.
    static func problems(bundleID: String?, info: [String: Any]) -> [String] {
        var problems: [String] = []
        if bundleID != "app.swoop.Swoop" { problems.append("the bundle identifier is wrong or missing") }
        if info["LSUIElement"] as? Bool != true { problems.append("LSUIElement is not set") }
        for key in requiredTexts where (info[key] as? String ?? "").isEmpty {
            problems.append("\(key) is missing")
        }
        return problems
    }
}
