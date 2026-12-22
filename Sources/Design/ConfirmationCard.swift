import SwiftUI

/// Asks before a risky action.
///
/// The main action has no keyboard shortcut. It runs from a click, from an assistive technology pressing it,
/// or from moving focus to it and pressing Space. Escape cancels, and Cancel asks for the keyboard focus
/// first. Only the first answer to a request counts.
///
/// What the card cannot do by itself, so the caller must:
/// - Show it in a window of its own that can become key. Return is ignored only while the focus is inside the
///   card, so another button with `.defaultAction` in the same window could still fire.
/// - Send no synthetic clicks or keys while it is showing. The card cannot tell them from the user's.
///
/// Buttons may only take the focus when "Keyboard navigation" is on in System Settings. Without it, Escape
/// still cancels and approving takes a click.
public struct ConfirmationCard: View {
    enum Field { case cancel, confirm }

    /// Everything that makes this a different question. A new value starts again with fresh focus and answer.
    private struct Identity: Hashable {
        let requestID: AnyHashable?
        let title: String
        let detail: String
        let confirmTitle: String
    }

    /// Deliberately none: a stray Return must never approve a risky action.
    static let confirmShortcut: KeyboardShortcut? = nil
    static let cancelShortcut: KeyboardShortcut? = .cancelAction

    /// Where the focus starts. Only tests change it.
    var initialFocus = Field.cancel

    private let requestID: AnyHashable?
    private let title: String
    private let detail: String
    private let confirmTitle: String
    private let cancelTitle: String
    private let isDestructive: Bool
    private let onConfirm: () -> Void
    private let onCancel: () -> Void

    /// Blank text is replaced with plain wording, so the card never asks an empty question.
    ///
    /// - Parameters:
    ///   - requestID: Identifies the request. Pass it whenever one view can show several requests in turn, so
    ///     that asking the same question twice is treated as two questions.
    ///   - title: The question, such as "Send this message?".
    ///   - detail: Exactly what will happen. Long text scrolls and says so.
    ///   - confirmTitle: A short verb for the action, such as "Send", never "OK". Cut off if it does not fit.
    ///   - cancelTitle: The safe choice. Cut off if it does not fit.
    ///   - isDestructive: True when the action loses something or cannot be undone. Draws the main action in red.
    ///   - onConfirm: Called at most once per request, and never after `onCancel`.
    ///   - onCancel: Called at most once per request, and never after `onConfirm`.
    public init(
        requestID: AnyHashable? = nil,
        title: String,
        detail: String,
        confirmTitle: String,
        cancelTitle: String = "Cancel",
        isDestructive: Bool,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.requestID = requestID
        self.title = title.nilIfBlank ?? "Allow this action?"
        self.detail = detail.nilIfBlank ?? "Swoop did not say what this will do."
        self.confirmTitle = confirmTitle.nilIfBlank ?? "Allow"
        self.cancelTitle = cancelTitle.nilIfBlank ?? "Cancel"
        self.isDestructive = isDestructive
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    public var body: some View {
        ConfirmationContent(
            initialFocus: initialFocus,
            title: title,
            detail: detail,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            isDestructive: isDestructive,
            onConfirm: onConfirm,
            onCancel: onCancel
        )
        .id(Identity(requestID: requestID, title: title, detail: detail, confirmTitle: confirmTitle))
    }
}

/// Decides which answer to a confirmation counts.
final class AnswerGate {
    enum Answer { case confirm, cancel }

    /// Confirm is ignored for this long, so a click already on its way when the card appears cannot approve.
    static let confirmDelay: TimeInterval = 0.5

    private var shownAt: TimeInterval?
    private var isAnswered = false

    func cardAppeared(at now: TimeInterval) {
        if shownAt == nil { shownAt = now }
    }

    /// True for the first answer only. An early Confirm is refused and does not count as an answer.
    func accepts(_ answer: Answer, at now: TimeInterval) -> Bool {
        guard !isAnswered else { return false }
        if answer == .confirm {
            guard let shownAt, now - shownAt >= Self.confirmDelay else { return false }
        }
        isAnswered = true
        return true
    }
}

/// Sizes and limits for the card's text.
enum ConfirmationLayout {
    static let contentWidth: CGFloat = 344
    static let scrollHeight: CGFloat = 160
    /// About six or seven lines at `contentWidth`. Anything longer scrolls.
    static let maximumCharacters = 300
    static let maximumLineBreaks = 6

    /// Whether the title and detail together are too long to show at full height.
    static func needsScrolling(_ text: String) -> Bool {
        text.count > maximumCharacters || text.filter(\.isNewline).count > maximumLineBreaks
    }
}

private struct ConfirmationContent: View {
    /// What the keypad's Enter key types.
    private static let keypadEnter = KeyEquivalent("\u{3}")

    @FocusState private var focus: ConfirmationCard.Field?
    @State private var gate = AnswerGate()
    let initialFocus: ConfirmationCard.Field
    let title: String
    let detail: String
    let confirmTitle: String
    let cancelTitle: String
    let isDestructive: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        FloatingPanel(accessibilityLabel: "Confirmation") {
            VStack(alignment: .leading, spacing: Spacing.large) {
                message
                buttons
            }
            .frame(width: ConfirmationLayout.contentWidth, alignment: .leading)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { answer(.cancel) }
        .defaultFocus($focus, initialFocus)
        .onAppear {
            gate.cardAppeared(at: ProcessInfo.processInfo.systemUptime)
            focus = initialFocus
        }
        .onKeyPress(keys: [.return, Self.keypadEnter]) { _ in .handled }
    }

    /// The title scrolls with the detail, because it may hold on-screen text of any length too.
    @ViewBuilder private var message: some View {
        if ConfirmationLayout.needsScrolling(title + detail) {
            VStack(alignment: .leading, spacing: Spacing.medium) {
                ScrollView { messageText.padding(Spacing.medium) }
                    .scrollIndicators(.visible)
                    .scrollIndicatorsFlash(onAppear: true)
                    .frame(height: ConfirmationLayout.scrollHeight)
                    .overlay {
                        AdaptiveBorder(shape: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    }
                Label("Scroll to read all of this before you decide.", systemImage: "arrow.up.and.down")
                    .font(Typography.caption)
                    .foregroundStyle(SwoopColor.warning)
            }
        } else {
            messageText
        }
    }

    private var messageText: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            Text(title)
                .font(Typography.title)
                .foregroundStyle(SwoopColor.text)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(Typography.body)
                .foregroundStyle(SwoopColor.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        HStack(spacing: Spacing.medium) {
            Button(cancelTitle, role: .cancel) { answer(.cancel) }
                .buttonStyle(.swoopSecondary)
                .keyboardShortcut(ConfirmationCard.cancelShortcut)
                .focused($focus, equals: .cancel)
            Button(confirmTitle, role: isDestructive ? .destructive : nil) { answer(.confirm) }
                .buttonStyle(.swoopPrimary)
                .keyboardShortcut(ConfirmationCard.confirmShortcut)
                .focused($focus, equals: .confirm)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func answer(_ answer: AnswerGate.Answer) {
        guard gate.accepts(answer, at: ProcessInfo.processInfo.systemUptime) else { return }
        switch answer {
        case .confirm: onConfirm()
        case .cancel: onCancel()
        }
    }
}
