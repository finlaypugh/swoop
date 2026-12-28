#if DEBUG
import SwiftUI

private let exampleWidth: CGFloat = 344

private struct ComponentGallery: View {
    var body: some View {
        VStack(spacing: Spacing.extraLarge) {
            FloatingPanel(accessibilityLabel: "Example panel") {
                VStack(alignment: .leading, spacing: Spacing.large) {
                    HStack {
                        Text("Scroll down a little").font(Typography.command)
                        Spacer()
                        ModelBadge(name: "Haiku", detail: "Auto")
                    }
                    HStack(spacing: Spacing.large) {
                        StateOrb(symbol: "cursorarrow.rays")
                        StateOrb(symbol: "ellipsis", activity: .working)
                        StateOrb(symbol: "mic.fill", activity: .listening)
                    }
                    HeardText("Open the example app")
                    StatusText("Looking at the screen")
                    StatusRow("Looking at the screen", symbol: "eye")
                    StatusRow("Done", tone: .success)
                    StatusRow("Practice mode is on", tone: .warning)
                    StatusRow("Could not find that button", tone: .danger)
                    HStack(spacing: Spacing.medium) {
                        Button("Later") {}.buttonStyle(.swoopSecondary)
                        Button("Continue") {}
                            .buttonStyle(.swoopPrimary)
                            .keyboardShortcut(.defaultAction)
                        Button("Unavailable") {}.buttonStyle(.swoopPrimary).disabled(true)
                    }
                }
                .frame(width: exampleWidth)
            }
            ClickMarker(target: "Example button")
        }
        .padding(Spacing.extraLarge)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// On its own, because no other default button may share a window with a confirmation.
private struct ConfirmationExample: View {
    let detail: String

    var body: some View {
        ConfirmationCard(
            title: "Delete 3 files?",
            detail: detail,
            confirmTitle: "Delete",
            isDestructive: true,
            onConfirm: {},
            onCancel: {}
        )
        .padding(Spacing.extraLarge)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ComponentGallery_Previews: PreviewProvider {
    static var previews: some View {
        ComponentGallery().preferredColorScheme(.light).previewDisplayName("Light")
        ComponentGallery().preferredColorScheme(.dark).previewDisplayName("Dark")
    }
}

struct Confirmation_Previews: PreviewProvider {
    static let short = "Swoop will move 3 example files to the Trash."

    static var previews: some View {
        ConfirmationExample(detail: short).preferredColorScheme(.light).previewDisplayName("Light")
        ConfirmationExample(detail: short).preferredColorScheme(.dark).previewDisplayName("Dark")
        ConfirmationExample(detail: String(repeating: short + "\n", count: 12)).previewDisplayName("Long")
    }
}
#endif
