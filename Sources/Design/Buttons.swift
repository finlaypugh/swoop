import SwiftUI

/// The one main action on a screen. A button with the destructive role is drawn in red.
///
/// For a harmless main action, add `.keyboardShortcut(.defaultAction)` so Return triggers it.
/// Never do that for an action that needs the user's approval; use `ConfirmationCard`.
public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ButtonBody(
            configuration: configuration,
            foreground: .white,
            fill: Self.fill(for: configuration.role),
            // Darker under white text, so contrast only goes up.
            shade: .black,
            borderOnlyWhenIncreased: true
        )
    }

    static func fill(for role: ButtonRole?) -> Color {
        role == .destructive ? SwoopColor.dangerFill : SwoopColor.accentFill
    }
}

/// Any other action, such as Cancel. A button with the destructive role has red text.
public struct SecondaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ButtonBody(
            configuration: configuration,
            foreground: Self.foreground(for: configuration.role),
            fill: SwoopColor.surface,
            // Lowers contrast a little on hover and press. The tests check it stays above the minimum.
            shade: Palette.secondaryShade.color,
            borderOnlyWhenIncreased: false
        )
    }

    static func foreground(for role: ButtonRole?) -> Color {
        role == .destructive ? SwoopColor.danger : SwoopColor.text
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    public static var swoopPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    public static var swoopSecondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

private struct ButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false
    let configuration: ButtonStyleConfiguration
    let foreground: Color
    let fill: Color
    let shade: Color
    let borderOnlyWhenIncreased: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        configuration.label
            .font(Typography.body.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, Spacing.large)
            .padding(.vertical, Spacing.medium)
            .background {
                shape.fill(fill)
                shape.fill(shade.opacity(shadeOpacity))
            }
            .overlay { AdaptiveBorder(shape: shape, onlyWhenIncreased: borderOnlyWhenIncreased) }
            .contentShape(shape)
            .contentShape(.focusEffect, shape)
            .opacity(isEnabled ? 1 : 0.5)
            .onHover { isHovering = $0 }
            .motion(Motion.quick, value: isHovering)
            .motion(Motion.quick, value: configuration.isPressed)
    }

    private var shadeOpacity: Double {
        guard isEnabled else { return 0 }
        if configuration.isPressed { return Palette.pressedOpacity }
        return isHovering ? Palette.hoverOpacity : 0
    }
}
