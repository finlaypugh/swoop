import Foundation
import SwoopShared

/// Bounds on what a command may carry, on top of `TaskLimits`. Used by the command reader and again by the step gate.
public enum ActionLimits {
    public static let longestLine = 20_000
    public static let longestAppName = 100
    public static let longestLabel = 200
    public static let longestAnswer = 4_000
    public static let longestReason = 500
    public static let elementIDs = 0...100_000
    public static let imagePixels = 0.0...20_000.0

    /// The action with key names spelled one way, or nil when any part of it is out of bounds.
    static func checked(_ action: Action) -> Action? {
        switch action {
        case let .click(target, _, count):
            return TaskLimits.clickCounts.contains(count) && isValid(target) ? action : nil
        case let .type(text):
            return isValidTypedText(text) ? action : nil
        case let .key(stroke):
            return KeyNames.canonical(stroke).map { .key($0) }
        case let .scroll(_, amount, target):
            return TaskLimits.scrollSteps.contains(amount) && (target.map(isValid) ?? true) ? action : nil
        case let .openApp(name), let .quitApp(name):
            return isValidAppName(name) ? action : nil
        case let .wait(seconds):
            return TaskLimits.waitSeconds.contains(seconds) ? action : nil
        }
    }

    static func isValid(_ target: ClickTarget) -> Bool {
        switch target {
        case let .element(id): return elementIDs.contains(id)
        case let .imagePoint(x, y, label):
            return imagePixels.contains(x) && imagePixels.contains(y) && isValidLabel(label)
        }
    }

    static func isValidTypedText(_ text: String) -> Bool {
        text.count <= TaskLimits.maxTypedCharacters && isValidProse(text, longest: TaskLimits.maxTypedCharacters * 4)
    }

    /// Not blank, counting invisible characters as blank.
    private static func isValidLabel(_ label: String) -> Bool {
        isValidProse(label, longest: longestLabel) && label.unicodeScalars.contains {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .format
        }
    }

    /// Text that is not blank or too long and holds no control characters except line breaks and tabs.
    static func isValidProse(_ text: String, longest: Int) -> Bool {
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= longest else { return false }
        return scalars.allSatisfy { scalar in
            if scalar == "\n" || scalar == "\r" || scalar == "\t" { return true }
            return !Scalars.isControl(scalar) && !Scalars.isDirectionControl(scalar)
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
