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
            fill: configuration.role == .destructive ? SwoopColor.dangerFill : SwoopColor.accentFill,
            border: .clear
        )
    }
}

/// Any other action, such as Cancel.
public struct SecondaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ButtonBody(
            configuration: configuration,
            foreground: SwoopColor.text,
            fill: SwoopColor.surface,
            border: SwoopColor.border
        )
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
    let border: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        configuration.label
            .font(Typography.body.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, Spacing.large)
            .padding(.vertical, Spacing.medium)
            .background {
                shape.fill(fill)
                shape.fill(shade)
            }
            .overlay { shape.strokeBorder(border) }
            .contentShape(shape)
            .contentShape(.focusEffect, shape)
            .opacity(isEnabled ? 1 : 0.5)
            .onHover { isHovering = $0 }
            .motion(Motion.quick, value: isHovering)
            .motion(Motion.quick, value: configuration.isPressed)
    }

    /// Darkens under white text and tints under normal text, so contrast is kept.
    private var shade: Color {
        guard isEnabled else { return .clear }
        let opacity = configuration.isPressed ? 0.2 : (isHovering ? 0.08 : 0)
        return .black.opacity(opacity)
    }
}
