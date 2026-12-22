import Foundation

/// A label from the screen, reduced to plain lowercase words so look-alike letters, invisible characters,
/// odd spacing and capitals cannot hide a risky word.
///
/// Only English is understood. Letters that cannot be mapped to A-Z make the label unreadable, and an
/// unreadable label always means "ask". Words in other languages written with A-Z are not recognised.
struct PlainText {
    /// Different ways of splitting the text into words. A rule fires if any of them matches.
    let readings: [[String]]
    /// Each reading with its gaps removed, for text such as "S-e-n-d". Only made for short text.
    let squashed: [String]
    /// False when some of the text could not be understood.
    let isReadable: Bool

    /// True when there is at least one letter or digit to go by.
    var hasContent: Bool { readings.contains { !$0.isEmpty } }

    /// Screen reading cuts labels at 200 characters, so a longer one may have lost a risky word at its end.
    static let longestReadable = 199
    private static let longestParsed = 2000
    private static let longestSquashed = 30

    init(_ raw: String) {
        var readable = true
        if raw.unicodeScalars.count > Self.longestReadable { readable = false }
        let start = String(String.UnicodeScalarView(raw.unicodeScalars.prefix(Self.longestParsed)))
        if start.unicodeScalars.contains(where: { Scalars.isDirectionControl($0) }) { readable = false }

        var clean = ""
        for scalar in start.decomposedStringWithCompatibilityMapping.unicodeScalars {
            if scalar == "'" || scalar == "\u{2019}" || scalar == "\u{02BC}" { continue }
            if scalar.isASCII {
                clean.unicodeScalars.append(scalar.value < 0x20 || scalar.value == 0x7F ? " " : scalar)
                continue
            }
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .format:
                continue
            default:
                break
            }
            if let letter = LookAlikes.latin(for: scalar) {
                clean += letter
            } else {
                if scalar.properties.isAlphabetic { readable = false }
                clean += " "
            }
        }

        var readings: [[String]] = []
        for text in [clean, LookAlikes.undoDigits(clean, one: "l"), LookAlikes.undoDigits(clean, one: "i")] {
            for words in [Self.words(text, splitCapitals: false), Self.words(text, splitCapitals: true)] {
                for reading in [words, Self.joinSpacedLetters(words)] where !readings.contains(reading) {
                    readings.append(reading)
                }
            }
        }
        self.readings = readings
        var squashed: [String] = []
        for reading in readings {
            let joined = reading.joined()
            if joined.count <= Self.longestSquashed, !squashed.contains(joined) { squashed.append(joined) }
        }
        self.squashed = squashed
        self.isReadable = readable
    }

    /// True when any reading has one of the words.
    func hasWord(in words: Set<String>) -> Bool {
        readings.contains { reading in reading.contains { words.contains($0) } }
            || squashed.contains { words.contains($0) }
    }

    /// True when any reading has the words next to each other, in order.
    func hasPhrase(_ phrase: [String]) -> Bool {
        guard !phrase.isEmpty else { return false }
        return readings.contains { reading in
            guard reading.count >= phrase.count else { return false }
            return (0...(reading.count - phrase.count)).contains { start in
                Array(reading[start..<(start + phrase.count)]) == phrase
            }
        }
    }

    private static func words(_ text: String, splitCapitals: Bool) -> [String] {
        var result: [String] = []
        var word = ""
        var lastWasLowercase = false
        for scalar in text.unicodeScalars {
            let isUpper = scalar.value >= 65 && scalar.value <= 90
            let isLower = scalar.value >= 97 && scalar.value <= 122
            let isDigit = scalar.value >= 48 && scalar.value <= 57
            if !(isUpper || isLower || isDigit) || (splitCapitals && isUpper && lastWasLowercase) {
                if !word.isEmpty { result.append(word.lowercased()) }
                word = ""
            }
            if isUpper || isLower || isDigit { word.unicodeScalars.append(scalar) }
            lastWasLowercase = isLower
        }
        if !word.isEmpty { result.append(word.lowercased()) }
        return result
    }

    /// Turns "s", "e", "n", "d" into "send".
    private static func joinSpacedLetters(_ words: [String]) -> [String] {
        var result: [String] = []
        var run: [String] = []
        for word in words {
            if word.count == 1 {
                run.append(word)
            } else {
                result += run.count >= 3 ? [run.joined()] : run
                run = []
                result.append(word)
            }
        }
        result += run.count >= 3 ? [run.joined()] : run
        return result
    }
}

/// Checks on single Unicode scalars.
enum Scalars {
    /// Characters that change the direction text is drawn in and so can disguise it.
    static func isDirectionControl(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }

    /// Characters that act like pressing return.
    static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    /// Control characters, and the private codes macOS uses for arrow and function keys.
    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || (0xF700...0xF7FF).contains(scalar.value)
    }
}

/// Letters from other alphabets, and digits, that are drawn like A-Z.
enum LookAlikes {
    static func latin(for scalar: Unicode.Scalar) -> String? {
        if let letter = table[scalar] { return letter }
        // White-on-black letters and flag letters.
        for start: UInt32 in [0x1F150, 0x1F170, 0x1F1E6] where scalar.value >= start && scalar.value < start + 26 {
            return Unicode.Scalar(65 + scalar.value - start).map { String(Character($0)) }
        }
        return nil
    }

    /// Undoes tricks such as "S3nd", "De1ete", "DeIete" (capital i) and "Subrnit". `one` is what a "1" is read as.
    static func undoDigits(_ text: String, one: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "0": result += "o"
            case "1", "!", "|": result += one
            case "3": result += "e"
            case "4", "@": result += "a"
            case "5", "$": result += "s"
            case "7": result += "t"
            case "I", "l": result += one == "l" || character == "l" ? one : "i"
            default: result.append(character)
            }
        }
        return result.replacingOccurrences(of: "rn", with: "m")
    }

    private static let table: [Unicode.Scalar: String] = {
        // Each pair: look-alikes, then the letters they stand for, in the same order.
        let pairs: [(String, String)] = [
            // Cyrillic
            ("\u{0410}\u{0412}\u{0415}\u{041A}\u{041C}\u{041D}\u{041E}\u{0420}\u{0421}\u{0422}\u{0423}\u{0425}\u{0406}\u{0408}\u{0405}", "ABEKMHOPCTYXIJS"),
            ("\u{0430}\u{0432}\u{0435}\u{043A}\u{043C}\u{043D}\u{043E}\u{0440}\u{0441}\u{0442}\u{0443}\u{0445}\u{0456}\u{0458}\u{0455}", "abekmhopctyxijs"),
            ("\u{0501}\u{051B}\u{051D}\u{04BB}\u{04CF}\u{04C0}\u{043F}\u{0433}\u{044C}\u{0475}\u{04AF}", "dqwhlInrbvy"),
            // Greek
            ("\u{0391}\u{0392}\u{0395}\u{0396}\u{0397}\u{0399}\u{039A}\u{039C}\u{039D}\u{039F}\u{03A1}\u{03A4}\u{03A5}\u{03A7}", "ABEZHIKMNOPTYX"),
            ("\u{03B1}\u{03B2}\u{03B5}\u{03B7}\u{03B9}\u{03BA}\u{03BD}\u{03BF}\u{03C1}\u{03C4}\u{03C5}\u{03C7}\u{03C9}\u{03B3}\u{03B4}\u{03C3}\u{03C2}", "abenikvoptuxwydoc"),
            // Armenian
            ("\u{0585}\u{057D}\u{0570}\u{0578}\u{0581}\u{0566}", "ouhngq"),
            // Latin letters with no plain form, and small capitals
            ("\u{0131}\u{0237}\u{0142}\u{0141}\u{00F8}\u{00D8}\u{0111}\u{0110}\u{0251}\u{0261}\u{0269}\u{0256}\u{0257}\u{0253}\u{01A5}", "ijlLoOdDagiddbp"),
            ("\u{1D00}\u{0299}\u{1D04}\u{1D05}\u{1D07}\u{A730}\u{0262}\u{029C}\u{026A}\u{1D0A}\u{1D0B}\u{029F}\u{1D0D}\u{0274}\u{1D0F}\u{1D18}\u{0280}\u{A731}\u{1D1B}\u{1D1C}\u{1D20}\u{1D21}\u{028F}\u{1D22}", "abcdefghijklmnoprstuvwyz"),
        ]
        var table: [Unicode.Scalar: String] = [
            "\u{00DF}": "ss", "\u{00E6}": "ae", "\u{00C6}": "AE", "\u{0153}": "oe", "\u{0152}": "OE",
        ]
        for (from, to) in pairs {
            for (odd, plain) in zip(from.unicodeScalars, to) { table[odd] = String(plain) }
        }
        return table
    }()
}
