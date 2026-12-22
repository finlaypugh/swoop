import SwiftUI

/// Asks before a risky action.
///
/// Escape cancels and Cancel starts with the keyboard focus. The main action has no shortcut and
/// Return is ignored, so it only runs from a click, or by moving focus to it and pressing Space.
public struct ConfirmationCard: View {
    /// Deliberately none: a stray Return must never approve a risky action.
    static let confirmShortcut: KeyboardShortcut? = nil
    static let cancelShortcut: KeyboardShortcut? = .cancelAction

    private enum Field { case cancel, confirm }

    @FocusState private var focus: Field?
    private let title: String
    private let detail: String
    private let confirmTitle: String
    private let cancelTitle: String
    private let isDestructive: Bool
    private let onConfirm: () -> Void
    private let onCancel: () -> Void

    /// - Parameters:
    ///   - title: The question, such as "Send this message?".
    ///   - detail: Exactly what will happen. Shown in full; long text scrolls.
    ///   - confirmTitle: A verb for the action, such as "Send", never "OK".
    public init(
        title: String,
        detail: String,
        confirmTitle: String,
        cancelTitle: String = "Cancel",
        isDestructive: Bool = false,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.detail = detail
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
        self.isDestructive = isDestructive
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    public var body: some View {
        FloatingPanel(accessibilityLabel: "Confirmation") {
            VStack(alignment: .leading, spacing: Spacing.large) {
                VStack(alignment: .leading, spacing: Spacing.medium) {
                    Text(title)
                        .font(Typography.title)
                        .foregroundStyle(SwoopColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    detailView
                }
                buttons
            }
            .frame(width: 344, alignment: .leading)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onCancel)
        .defaultFocus($focus, .cancel)
        .onAppear { focus = .cancel }
        .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")]) { _ in .handled }
    }

    @ViewBuilder private var detailView: some View {
        let text = Text(detail)
            .font(Typography.body)
            .foregroundStyle(SwoopColor.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if Self.needsScrolling(detail) {
            ScrollView { text }
                .frame(height: 160)
        } else {
            text
        }
    }

    private var buttons: some View {
        HStack(spacing: Spacing.medium) {
            Spacer(minLength: 0)
            Button(cancelTitle, role: .cancel, action: onCancel)
                .buttonStyle(.swoopSecondary)
                .keyboardShortcut(Self.cancelShortcut)
                .focused($focus, equals: .cancel)
            Button(confirmTitle, role: isDestructive ? .destructive : nil, action: onConfirm)
                .buttonStyle(.swoopPrimary)
                .keyboardShortcut(Self.confirmShortcut)
                .focused($focus, equals: .confirm)
                .accessibilityHint(detail)
        }
    }

    /// Long details scroll so they can never push the buttons off screen.
    static func needsScrolling(_ detail: String) -> Bool {
        detail.count > 300 || detail.filter(\.isNewline).count > 6
    }
}
