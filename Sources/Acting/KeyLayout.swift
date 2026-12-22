import Carbon.HIToolbox
import Foundation
import SwoopShared

/// Finds the key that types a character on the current keyboard layout.
public protocol KeyLayoutResolving: Sendable {
    /// `command` asks for the layout used while Command is held. Returns nil when no key matches.
    func keyCode(for character: String, command: Bool) async -> UInt16?
}

/// Reads the user's real layout. A fixed US table would turn Cmd+A into Cmd+Q on a French keyboard.
public struct SystemKeyLayout: KeyLayoutResolving {
    public init() {}

    public func keyCode(for character: String, command: Bool) async -> UInt16? {
        // Text Input Source calls must be made on the main thread.
        await MainActor.run { Self.lookUp(character, command: command) }
    }

    private static let keypad: Set<UInt16> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]

    @MainActor
    private static func lookUp(_ character: String, command: Bool) -> UInt16? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        let modifierState = command ? UInt32((cmdKey >> 8) & 0xFF) : 0
        return data.withUnsafeBytes { raw -> UInt16? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in UInt16(0)..<128 where !keypad.contains(code) {
                var deadKeys: UInt32 = 0
                var length = 0
                var units = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), modifierState, keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, units.count, &length, &units)
                if status == noErr, length > 0, String(utf16CodeUnits: units, count: length) == character {
                    return code
                }
            }
            return nil
        }
    }
}

/// Virtual key codes that do not depend on the layout.
enum FixedKeyCodes {
    static let named: [String: UInt16] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "forwarddelete": 117,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    ]

    /// Modifiers in the order they are pressed.
    static let modifiers: [(modifier: KeyModifier, code: UInt16)] = [
        (.control, 59), (.option, 58), (.shift, 56), (.command, 55),
    ]
}
