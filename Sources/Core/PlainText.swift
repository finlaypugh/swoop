import Foundation

/// Text from the screen reduced to plain lowercase words, so that look-alike letters, invisible characters, odd
/// spacing and capitals cannot hide a risky word.
///
/// Anything that cannot be read as A-Z, digits, punctuation or a well-known symbol makes the text unreadable. So does
/// any Greek, Cyrillic or Armenian letter, even one that is also read as the A-Z letter it looks like. The
/// safety checks ask about unreadable text on whatever they press or type into.
struct PlainText {
    /// Different ways of splitting the text into words, each word as its `skeleton`.
    let readings: [[String]]
    /// Each reading with its gaps removed, for text such as "Se-nd". Only made for short text.
    let squashed: [String]
    /// False when some of the text could not be understood, or when it may have been cut off.
    let isReadable: Bool
    /// True when there is at least one letter or digit to go by.
    let hasContent: Bool
    /// True when there is a currency sign in the text, as on a button that buys something.
    let hasPrice: Bool

    /// Screen reading cuts labels at 200 characters, so a longer one may have lost a risky word at its end.
    static let longestReadable = 199
    private static let longestParsed = 2000
    private static let longestSquashed = 30

    init(_ raw: String) {
        let start = String(String.UnicodeScalarView(raw.unicodeScalars.prefix(Self.longestParsed)))
        var readable = raw.unicodeScalars.count <= Self.longestReadable
            && !start.unicodeScalars.contains { Scalars.isDirectionControl($0) }
        var price = false
        var clean = ""
        for scalar in start.decomposedStringWithCompatibilityMapping.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .currencySymbol { price = true }
            if Self.apostrophes.contains(scalar) {
                clean += "'"
            } else if scalar.isASCII {
                clean.unicodeScalars.append(category == .control ? " " : scalar)
            } else if [.nonspacingMark, .enclosingMark, .format].contains(category) {
                continue
            } else if let letter = LookAlikes.latin(for: scalar) {
                clean += letter
                if LookAlikes.isOtherAlphabet(scalar) { readable = false }
            } else {
                if !Self.isPlainSign(scalar, category) { readable = false }
                clean += " "
            }
        }

        // Digits and signs may stand for letters ("S3nd", "$end") or simply sit next to a word ("Buy!", "Send2").
        // An apostrophe may sit inside a word ("Don't") or join two ("S'abonner").
        let apart = clean
        clean = apart.replacingOccurrences(of: "'", with: "")
        let signsAsLetters = clean.replacingOccurrences(of: "$", with: "s").replacingOccurrences(of: "@", with: "a")
            .replacingOccurrences(of: "!", with: "l").replacingOccurrences(of: "|", with: "l")
        let withoutDigits = String(clean.map { $0.isNumber ? " " : $0 })
        var split: [[String]] = []
        for text in [clean, signsAsLetters, withoutDigits, apart] {
            for words in [Self.words(text, splitCapitals: false), Self.words(text, splitCapitals: true)] {
                for reading in [words, Self.joinSpacedLetters(words)] where !split.contains(reading) {
                    split.append(reading)
                }
            }
        }
        readings = split.map { $0.map { Self.skeleton($0) } }
        squashed = split.map { $0.joined() }.filter { $0.count <= Self.longestSquashed }.map { Self.skeleton($0) }
        isReadable = readable
        hasContent = !(split.first ?? []).isEmpty
        hasPrice = price
    }

    /// The word with letters and digits that are easily mixed up made the same: i, l and 1, o and 0, rn and m.
    /// Both sides of every comparison go through this, so any mixture of tricks in one word is seen through.
    /// Plain numbers stay numbers: "5311" is not "sell" and "800K" is not "book".
    static func skeleton(_ word: String) -> String {
        let digits = word.filter { $0.isNumber }.count
        let isShortened = digits >= 3 && digits == word.count - 1 && (word.last.map { "kmbKMB".contains($0) } ?? false)
        if digits == word.count || isShortened { return word.lowercased() }
        var result = ""
        for character in word.lowercased() {
            switch character {
            case "i", "1": result += "l"
            case "0": result += "o"
            case "3": result += "e"
            case "4": result += "a"
            case "5": result += "s"
            case "7": result += "t"
            case "8": result += "b"
            default: result.append(character)
            }
        }
        return result.replacingOccurrences(of: "rn", with: "m")
    }

    /// True when any reading has one of the words.
    func hasWord(in words: WordSet) -> Bool {
        readings.contains { reading in reading.contains { words.skeletons.contains($0) } }
            || squashed.contains { words.skeletons.contains($0) }
    }

    /// True when the whole text is one of the words.
    func isWord(in words: WordSet) -> Bool {
        squashed.contains { words.skeletons.contains($0) }
    }

    /// True when any reading starts with one of the words.
    func startsWithWord(in words: WordSet) -> Bool {
        readings.contains { reading in reading.first.map { words.skeletons.contains($0) } ?? false }
    }

    /// True when any single word holds these letters, as "newpassword2" holds "passw".
    func hasWord(containing letters: String) -> Bool {
        let wanted = Self.skeleton(letters)
        return readings.contains { reading in reading.contains { $0.contains(wanted) } }
    }

    /// True when any reading has the words next to each other, in order.
    func hasPhrase(_ words: String...) -> Bool { hasPhrase(words) }

    func hasPhrase(_ words: [String]) -> Bool {
        let phrase = words.map { Self.skeleton($0) }
        return readings.contains { reading in
            guard !phrase.isEmpty, reading.count >= phrase.count else { return false }
            return (0...(reading.count - phrase.count)).contains { start in
                Array(reading[start..<(start + phrase.count)]) == phrase
            }
        }
    }

    /// Punctuation, spaces and symbols whose meaning is plain. Other pictures, such as a bin, may mean anything.
    private static func isPlainSign(_ scalar: Unicode.Scalar, _ category: Unicode.GeneralCategory) -> Bool {
        switch category {
        case .control, .spaceSeparator, .lineSeparator, .paragraphSeparator, .currencySymbol, .dashPunctuation,
             .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .connectorPunctuation,
             .otherPunctuation:
            return true
        default:
            return plainSymbols.contains(scalar)
        }
    }

    private static let apostrophes: Set<Unicode.Scalar> = ["'", "\u{2018}", "\u{2019}", "\u{02BC}"]

    private static let plainSymbols = Set(
        ("\u{2190}\u{2191}\u{2192}\u{2193}\u{2194}\u{2318}\u{2303}\u{2325}\u{21E7}\u{00D7}\u{00F7}\u{2212}\u{00B1}\u{2264}\u{2265}"
            + "\u{2248}\u{00B0}\u{00A9}\u{00AE}\u{25B6}\u{25C0}\u{25BA}\u{25C4}\u{25B8}\u{25BE}\u{25BC}\u{25B2}\u{25CF}\u{25CB}\u{25A0}\u{25A1}"
            + "\u{2605}\u{2606}\u{23F8}\u{23F9}\u{23ED}\u{23EE}\u{23EF}").unicodeScalars)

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

/// Words to look for, kept in the form `PlainText` compares.
struct WordSet: ExpressibleByArrayLiteral, Sendable {
    let skeletons: Set<String>

    init(_ words: [String]) { skeletons = Set(words.map { PlainText.skeleton($0) }) }
    init(arrayLiteral elements: String...) { self.init(elements) }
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

/// Letters from other alphabets that are drawn like A-Z.
enum LookAlikes {
    static func latin(for scalar: Unicode.Scalar) -> String? {
        if let letter = table[scalar] { return letter }
        // White-on-black letters and flag letters.
        for start: UInt32 in [0x1F150, 0x1F170, 0x1F1E6] where scalar.value >= start && scalar.value < start + 26 {
            return Unicode.Scalar(65 + scalar.value - start).map { String(Character($0)) }
        }
        return nil
    }

    /// Greek, Cyrillic and Armenian letters. A word may be made of nothing but look-alikes and still be a real word there.
    static func isOtherAlphabet(_ scalar: Unicode.Scalar) -> Bool { (0x0370...0x058F).contains(scalar.value) }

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
            "\u{2202}": "d",
        ]
        for (from, to) in pairs {
            for (odd, plain) in zip(from.unicodeScalars, to) { table[odd] = String(plain) }
        }
        return table
    }()
}
