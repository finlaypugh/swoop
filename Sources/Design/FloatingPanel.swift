import SwiftUI

/// A translucent rounded panel with a soft shadow, for the command bar and cards.
///
/// Leave at least `Spacing.extraLarge` of clear window around it so the shadow is not cut off.
public struct FloatingPanel<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private let accessibilityLabel: String
    private let content: Content

    /// - Parameter accessibilityLabel: What VoiceOver calls the panel, such as "Swoop command bar".
    public init(accessibilityLabel: String, @ViewBuilder content: () -> Content) {
        self.accessibilityLabel = accessibilityLabel
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        content
            .padding(Spacing.large)
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(SwoopColor.surface)
                    } else {
                        shape.fill(.regularMaterial)
                        shape.fill(SwoopColor.surface.opacity(Palette.surfaceOpacity))
                    }
                }
                .compositingGroup()
                .elevation(.panel)
            }
            .overlay {
                shape
                    .strokeBorder(contrast == .increased ? SwoopColor.text : SwoopColor.border)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityLabel)
    }
}
