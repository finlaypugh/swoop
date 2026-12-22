import Foundation

/// Makes text taken from the screen safe to put in a message to the model.
///
/// Screen text goes between `openingDelimiter` and `closingDelimiter`, which mark it as information and never as an
/// instruction. Text that could write its own closing delimiter would escape from that block, so every string that
/// came from the screen (labels, values, roles, window titles, app names) must pass through `clean` first.
public enum ScreenText {
    /// Starts the block of screen text.
    public static let openingDelimiter = "<screen>"
    /// Ends the block of screen text.
    public static let closingDelimiter = "</screen>"
    /// Longest cleaned string, in Unicode scalars, not counting the ellipsis that marks a cut.
    public static let maxLength = 200

    /// Returns the text on one line, at most `limit` scalars long, with no angle brackets, double quotes, control
    /// characters or characters that cannot be seen.
    public static func clean(_ text: String, limit: Int = maxLength) -> String {
        var output = String.UnicodeScalarView()
        var count = 0
        var needsSpace = false
        for scalar in text.unicodeScalars {
            if isInvisible(scalar) { continue }
            var next = scalar
            switch scalar {
            case "<", "\u{FF1C}", "\u{FE64}":
                next = "\u{2039}"
            case ">", "\u{FF1E}", "\u{FE65}":
                next = "\u{203A}"
            case "\"", "\u{FF02}":
                next = "'"
            default:
                switch scalar.properties.generalCategory {
                case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                    needsSpace = count > 0
                    continue
                case .format, .privateUse, .surrogate, .unassigned:
                    continue
                default:
                    break
                }
            }
            if count + (needsSpace ? 2 : 1) > limit {
                output.append("\u{2026}")
                break
            }
            if needsSpace {
                output.append(" ")
                count += 1
                needsSpace = false
            }
            output.append(next)
            count += 1
        }
        return String(output)
    }

    /// Characters that show nothing: variation selectors, Hangul fillers, zero-width characters and the like, and the
    /// blank Braille cell, which Unicode does not list with them.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isDefaultIgnorableCodePoint || scalar == "\u{2800}"
    }

    /// Breaks the delimiters in text that sits outside the screen block, such as the user's own request: also when they
    /// are spaced out, hold invisible characters or attributes, or miss their closing bracket. Other text, such as
    /// "<screenshot>" or "x < screen width", is unchanged.
    public static func withoutDelimiters(_ text: String) -> String {
        let hidden = "\\p{Cf}\\p{Default_Ignorable_Code_Point}\u{2800}"
        let open = "[<\u{FF1C}\u{FE64}]"
        let close = "[>\u{FF1E}\u{FE65}]"
        let slash = "[/\u{FF0F}]"
        let name = "screen".map { String($0) }.joined(separator: "[\(hidden)]*") + "(?![\\p{L}\\p{N}_-])"
        let shapes = [
            // A closing delimiter, finished or not.
            "[\\s\(hidden)]*\(slash)[\\s/\u{FF0F}\(hidden)]*\(name)",
            // An opening one, however it is spaced.
            "[\\s\(hidden)]*\(name)[\\s/\(hidden)]*\(close)",
            // An opening one with attributes, or cut off at the end of the text.
            "[\(hidden)]*\(name)(?:\\s[^<>]*\(close)|[\\s/\(hidden)]*$)",
        ]
        return text.replacingOccurrences(
            of: "\(open)(?=\(shapes.joined(separator: "|")))",
            with: "\u{2039}",
            options: [.regularExpression, .caseInsensitive]
        )
    }
}
