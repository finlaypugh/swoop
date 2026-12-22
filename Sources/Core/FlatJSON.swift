import Foundation

/// Reads one JSON object whose values are only strings and numbers.
///
/// Written by hand because `JSONSerialization` quietly accepts repeated keys and blurs true/false with 1/0.
/// Anything else (nested values, true, false, null, repeated keys, text before or after) gives nil.
struct FlatJSON {
    enum Value: Equatable {
        case string(String)
        case number(Double, isInteger: Bool)
    }

    static func object(from text: String) -> [String: Value]? {
        var reader = FlatJSON(text)
        return reader.readObject()
    }

    private let scalars: [Unicode.Scalar]
    private var index = 0

    private init(_ text: String) {
        scalars = Array(text.unicodeScalars)
    }

    private var current: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    private mutating func skipSpaces() {
        while let scalar = current, scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" { index += 1 }
    }

    private mutating func take(_ expected: Unicode.Scalar) -> Bool {
        guard current == expected else { return false }
        index += 1
        return true
    }

    private mutating func readObject() -> [String: Value]? {
        var result: [String: Value] = [:]
        skipSpaces()
        guard take("{") else { return nil }
        repeat {
            skipSpaces()
            guard let key = readString() else { return nil }
            skipSpaces()
            guard take(":") else { return nil }
            skipSpaces()
            guard let value = readValue(), result[key] == nil else { return nil }
            result[key] = value
            skipSpaces()
        } while take(",")
        guard take("}") else { return nil }
        skipSpaces()
        return index == scalars.count ? result : nil
    }

    private mutating func readValue() -> Value? {
        if current == "\"" { return readString().map { .string($0) } }
        return readNumber()
    }

    private mutating func readDigits() -> Int {
        let start = index
        while let scalar = current, scalar.value >= 48, scalar.value <= 57 { index += 1 }
        return index - start
    }

    private mutating func readNumber() -> Value? {
        let start = index
        _ = take("-")
        let firstDigit = current
        let digits = readDigits()
        guard digits > 0, digits == 1 || firstDigit != "0" else { return nil }
        var isInteger = true
        if take(".") {
            isInteger = false
            guard readDigits() > 0 else { return nil }
        }
        if take("e") || take("E") {
            isInteger = false
            if !take("+") { _ = take("-") }
            guard readDigits() > 0 else { return nil }
        }
        let text = String(String.UnicodeScalarView(scalars[start..<index]))
        guard let number = Double(text), number.isFinite else { return nil }
        return .number(number, isInteger: isInteger)
    }

    private mutating func readString() -> String? {
        guard take("\"") else { return nil }
        var result = String.UnicodeScalarView()
        while let scalar = current {
            index += 1
            if scalar == "\"" { return String(result) }
            if scalar.value < 0x20 { return nil }
            if scalar == "\\" {
                guard let escaped = readEscape() else { return nil }
                result.append(escaped)
            } else {
                result.append(scalar)
            }
        }
        return nil
    }

    private mutating func readEscape() -> Unicode.Scalar? {
        guard let scalar = current else { return nil }
        index += 1
        switch scalar {
        case "\"", "\\", "/": return scalar
        case "b": return "\u{08}"
        case "f": return "\u{0C}"
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "u": return readUnicodeEscape()
        default: return nil
        }
    }

    private mutating func readUnicodeEscape() -> Unicode.Scalar? {
        guard let first = readFourHexDigits() else { return nil }
        guard (0xD800...0xDBFF).contains(first) else { return Unicode.Scalar(first) }
        guard take("\\"), take("u"), let second = readFourHexDigits(), (0xDC00...0xDFFF).contains(second) else {
            return nil
        }
        return Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00))
    }

    private mutating func readFourHexDigits() -> UInt32? {
        guard index + 4 <= scalars.count else { return nil }
        var value: UInt32 = 0
        for scalar in scalars[index..<(index + 4)] {
            guard scalar.isASCII, let digit = Character(scalar).hexDigitValue else { return nil }
            value = value * 16 + UInt32(digit)
        }
        index += 4
        return value
    }
}
