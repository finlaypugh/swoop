import Foundation
import SwoopShared

/// Bounds on what a command may carry, on top of `TaskLimits`. Used by the command reader and again by the step gate.
public enum ActionLimits {
    /// In bytes. The longest text allowed can be 5,000 emoji, each written as 12 characters.
    public static let longestLine = 65_536
    public static let longestAppName = 100
    public static let longestLabel = 200
    public static let longestAnswer = 4_000
    public static let longestReason = 500
    public static let elementIDs = 0...100_000
    public static let imagePixels = 0.0...20_000.0

    /// The action with key names spelled one way, or nil when any part of it is out of bounds.
    static func checked(_ action: Action) -> Action? {
        guard action.isWithinLimits, action.target.map({ isValid($0) }) ?? true else { return nil }
        switch action {
        case let .type(text):
            return isValidProse(text, longest: TaskLimits.maxTypedCharacters) ? action : nil
        case let .key(stroke):
            return KeyNames.canonical(stroke).map { .key($0) }
        case let .openApp(name):
            // "com.apple.Terminal" ends like a script, but is an app.
            let isScript = SafetyPolicy.hasScriptEnding(name) && !name.lowercased().hasSuffix(".app")
                && name.lowercased() != "com.apple.terminal"
            return isValidAppName(name) && !isScript ? action : nil
        case let .quitApp(name):
            return isValidAppName(name) ? action : nil
        case .click, .scroll, .openSite, .wait:
            return action
        }
    }

    private static func isValid(_ target: ClickTarget) -> Bool {
        switch target {
        case let .element(id):
            return elementIDs.contains(id)
        case let .imagePoint(x, y, label):
            return imagePixels.contains(x) && imagePixels.contains(y) && isValidProse(label, longest: longestLabel)
        }
    }

    /// Words for the user: like `isValidProse`, and with something in them to read.
    static func isValidMessage(_ text: String, longest: Int) -> Bool {
        isValidProse(text, longest: longest) && !ScreenText.clean(text, limit: 1).isEmpty
    }

    /// Text that is not empty or too long and holds no control characters except line breaks and tabs.
    static func isValidProse(_ text: String, longest: Int) -> Bool {
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= longest else { return false }
        return scalars.allSatisfy { scalar in
            if scalar == "\n" || scalar == "\r" || scalar == "\t" { return true }
            return !Scalars.isControl(scalar) && !Scalars.isDirectionControl(scalar)
        }
    }

    /// False for text with characters that act as keys or hide what the text says. The part that types refuses the same
    /// ones, so the user is never asked about text that then fails.
    static func canBeTyped(_ text: String) -> Bool {
        // The most macOS accepts for one character in a key event, in UTF-16 units.
        guard text.allSatisfy({ $0.utf16.count <= 20 }) else { return false }
        return text.unicodeScalars.allSatisfy { scalar -> Bool in
            if scalar == "\n" || scalar == "\r" || scalar == "\t" { return true }
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .privateUse: return false
            default: break
            }
            switch scalar.value {
            case 0x200C, 0x200D, 0xFE00...0xFE0F: return true // Emoji and some scripts need these.
            default: return !scalar.properties.isDefaultIgnorableCodePoint
            }
        }
    }

    /// A bare app name or bundle identifier. Never a path, a web address or something that reads as an option.
    static func isValidAppName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard let first = scalars.first, scalars.count <= longestAppName else { return false }
        guard first != "-", first != ".", first != "~" else { return false }
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        guard scalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil }) else {
            return false
        }
        return scalars.allSatisfy { scalar in
            !Scalars.isControl(scalar) && !Scalars.isLineBreak(scalar)
                && scalar.properties.generalCategory != .format
                && scalar != "/" && scalar != "\\" && scalar != ":"
        }
    }
}
