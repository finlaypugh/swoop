import SwiftUI
import SwoopDesign

/// Turns the microphone on and off. Filled while it is on.
struct MicrophoneButton: View {
    static let diameter: CGFloat = 32

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: Self.symbol(isOn: isOn))
                .font(Typography.body.weight(.semibold))
                .foregroundStyle(isOn ? Color.white : SwoopColor.text)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(isOn ? SwoopColor.accentFill : SwoopColor.secondaryText.opacity(0.12), in: Circle())
                .overlay {
                    if contrast == .increased { Circle().strokeBorder(SwoopColor.text) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .motion(Motion.quick, value: isOn)
        .help(isOn ? "Turn the microphone off" : "Turn the microphone on")
        .accessibilityLabel("Microphone")
        .accessibilityValue(isOn ? "On" : "Off")
    }

    static func symbol(isOn: Bool) -> String { isOn ? "mic.fill" : "mic" }
}
