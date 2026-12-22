#if DEBUG
import SwiftUI

private struct Gallery: View {
    var body: some View {
        VStack(spacing: Spacing.extraLarge) {
            FloatingPanel(accessibilityLabel: "Example panel") {
                VStack(alignment: .leading, spacing: Spacing.large) {
                    HStack {
                        Text("Scroll down a little").font(Typography.command)
                        Spacer()
                        ModelBadge(name: "Haiku", detail: "Auto")
                    }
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
                .frame(width: 344)
            }
            ConfirmationCard(
                title: "Delete 3 files?",
                detail: "Swoop will move 3 example files to the Trash.",
                confirmTitle: "Delete",
                isDestructive: true,
                onConfirm: {},
                onCancel: {}
            )
            ClickMarker(target: "Example button")
        }
        .padding(Spacing.extraLarge)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct Gallery_Previews: PreviewProvider {
    static var previews: some View {
        Gallery().preferredColorScheme(.light).previewDisplayName("Light")
        Gallery().preferredColorScheme(.dark).previewDisplayName("Dark")
    }
}
#endif
