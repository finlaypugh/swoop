import Foundation

extension String {
    /// The text without surrounding blanks, or nil when nothing visible is left.
    var nilIfBlank: String? {
        guard !unicodeScalars.allSatisfy(\.isBlank) else { return nil }
        return trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }

    /// The text with every invisible character that changes the reading direction replaced by "�".
    /// Such characters can make a name such as "gpj.exe" look like "exe.jpg".
    var markingDirectionControls: String {
        var result = UnicodeScalarView()
        for scalar in unicodeScalars {
            result.append(scalar.properties.isBidiControl ? "\u{FFFD}" : scalar)
        }
        return String(result)
    }
}

private extension Unicode.Scalar {
    /// Draws nothing: spaces, control characters, fillers such as U+3164, and the empty Braille cell.
    var isBlank: Bool {
        CharacterSet.whitespacesAndNewlines.contains(self)
            || CharacterSet.controlCharacters.contains(self)
            || properties.isDefaultIgnorableCodePoint
            || value == 0x2800
    }
}
