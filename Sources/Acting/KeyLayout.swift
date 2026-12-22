import Carbon.HIToolbox
import CoreGraphics
import Foundation
import SwoopShared

/// A key on the current keyboard, and whether it needs Shift to give the wanted character.
struct KeyMatch: Equatable, Sendable {
    var code: UInt16
    var needsShift: Bool
}

/// Finds the key that types a character on the current keyboard layout.
protocol KeyLayoutResolving: Sendable {
    /// Returns nil when no key matches; throws when the layout cannot be read. `modifiers` are held during the press.
    func find(_ character: String, modifiers: Set<KeyModifier>) async throws -> KeyMatch?
}

/// The search through a layout, apart from the system calls.
enum KeySearch {
    /// What is held while a key is translated to a character.
    enum Layer: CaseIterable {
        case base, shift, command, commandShift
    }

    private static let keypad: Set<UInt16> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
    private static let codes = (UInt16(0)..<128).filter { !keypad.contains($0) }

    static func find(
        _ character: String, modifiers: Set<KeyModifier>, translate: (UInt16, Layer) -> String?
    ) -> KeyMatch? {
        func first(_ layer: Layer, where isUsable: (UInt16) -> Bool = { _ in true }) -> UInt16? {
            codes.first { translate($0, layer) == character && isUsable($0) }
        }
        if modifiers.contains(.command) {
            if let code = first(.command) { return KeyMatch(code: code, needsShift: false) }
            if let code = first(.commandShift) { return KeyMatch(code: code, needsShift: true) }
            // Some layouts ignore Shift while Command is held. Trust the Shift layer only for a key that Command does
            // not turn into another one, or this could press a different shortcut.
            let code = first(.shift) { translate($0, .command) == translate($0, .base) }
            return code.map { KeyMatch(code: $0, needsShift: true) }
        }
        if let code = first(.base) { return KeyMatch(code: code, needsShift: false) }
        if let code = first(.shift) { return KeyMatch(code: code, needsShift: true) }
        // Layouts without Latin letters have them on the Command layer, which is where Ctrl shortcuts find them too.
        if modifiers.contains(.control) || modifiers.contains(.option) {
            return first(.command).map { KeyMatch(code: $0, needsShift: false) }
        }
        return nil
    }
}

/// Reads the user's real layout. A fixed US table would turn Cmd+A into Cmd+Q on a French keyboard.
struct SystemKeyLayout: KeyLayoutResolving {
    func find(_ character: String, modifiers: Set<KeyModifier>) async throws -> KeyMatch? {
        // Text Input Source calls must be made on the main thread.
        try await MainActor.run { try Self.lookUp(character, modifiers: modifiers) }
    }

    @MainActor
    private static func lookUp(_ character: String, modifiers: Set<KeyModifier>) throws -> KeyMatch? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { throw ActingError.layoutUnavailable }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        return try data.withUnsafeBytes { raw -> KeyMatch? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                throw ActingError.layoutUnavailable
            }
            return KeySearch.find(character, modifiers: modifiers) { code, layer in
                var deadKeys: UInt32 = 0
                var length = 0
                var units = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), modifierState(layer), keyboardType,
                    OptionBits(0), &deadKeys, units.count, &length, &units)
                // A dead key gives nothing until the next key, so it does not count as its character.
                guard status == noErr, length > 0 else { return nil }
                return String(utf16CodeUnits: units, count: length)
            }
        }
    }

    static func modifierState(_ layer: KeySearch.Layer) -> UInt32 {
        let held: Int
        switch layer {
        case .base: held = 0
        case .shift: held = shiftKey
        case .command: held = cmdKey
        case .commandShift: held = cmdKey | shiftKey
        }
        return UInt32((held >> 8) & 0xFF)
    }
}

/// Virtual key codes that do not depend on the layout.
enum FixedKeyCodes {
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let escape: UInt16 = 53
    static let capsLock: UInt16 = 57
    static let function: UInt16 = 63

    /// One entry for each of `KeyStroke.namedKeys`.
    static let named: [String: UInt16] = [
        "return": returnKey, "tab": tab, "space": 49, "delete": 51, "escape": escape, "forwarddelete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    ]

    /// Modifiers in the order they are pressed.
    static let modifiers: [(modifier: KeyModifier, code: UInt16)] = [
        (.control, 59), (.option, 58), (.shift, 56), (.command, 55),
    ]

    /// Flags a real keyboard always sets for these keys. Some shortcuts only match with them.
    static func ownFlags(of code: UInt16) -> CGEventFlags {
        switch code {
        case 123...126: return [.maskSecondaryFn, .maskNumericPad]
        case 115, 116, 117, 119, 121: return .maskSecondaryFn
        default: return []
        }
    }
}
