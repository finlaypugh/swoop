import AppKit
import SwiftUI

/// Asks before a risky action.
///
/// The main action has no keyboard shortcut. It runs from a click, from an assistive technology pressing it,
/// or from moving the focus to it and pressing Space. Escape cancels. The card itself takes the keyboard focus
/// first, so a stray Return, Enter or Space answers nothing. Only the first answer to a request counts.
///
/// What the card cannot do by itself, so the caller must:
/// - Show it in a window of its own that can become key. Return is ignored only while the focus is inside the
///   card, so another button with `.defaultAction` in the same window could still fire.
/// - Send no synthetic clicks or keys while it is showing. The card cannot tell them from the user's.
///
/// Buttons can only take the focus when "Keyboard navigation" is on in System Settings. Without it, Escape
/// still cancels and approving takes a click.
public struct ConfirmationCard: View {
    /// What the user is asked to approve. A change restarts the delay before Confirm works.
    struct Wording: Hashable {
        let title: String
        let detail: String
        let confirmTitle: String
        let isDestructive: Bool
    }

    /// Deliberately none: a stray Return must never approve a risky action.
    static let confirmShortcut: KeyboardShortcut? = nil
    static let cancelShortcut: KeyboardShortcut? = .cancelAction

    private let requestID: AnyHashable?
    let wording: Wording
    let cancelTitle: String
    private let onConfirm: () -> Void
    private let onCancel: () -> Void

    /// Blank text is replaced with plain wording, so the card never asks an empty question. Invisible
    /// characters that change the reading direction are shown as "�", so they cannot disguise the action.
    ///
    /// - Parameters:
    ///   - requestID: Identifies the request. Pass it whenever one view can show several requests in turn. A
    ///     request keeps its answer even if its text changes. Without an id, new text is a new request and
    ///     asking the same question again is not.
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
        self.wording = Wording(
            title: Self.displayed(title, ifBlank: "Allow this action?"),
            detail: Self.displayed(detail, ifBlank: "Swoop did not say what this will do."),
            confirmTitle: Self.displayed(confirmTitle, ifBlank: "Allow"),
            isDestructive: isDestructive
        )
        self.cancelTitle = Self.displayed(cancelTitle, ifBlank: "Cancel")
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    private static func displayed(_ text: String, ifBlank fallback: String) -> String {
        text.nilIfBlank?.markingDirectionControls ?? fallback
    }

    public var body: some View {
        // A new id starts again with fresh focus and no answer.
        ConfirmationContent(wording: wording, cancelTitle: cancelTitle, onConfirm: onConfirm, onCancel: onCancel)
            .id(requestID ?? AnyHashable(wording))
    }
}

/// Decides which answer to a confirmation counts.
final class AnswerGate {
    enum Answer { case confirm, cancel }

    /// Confirm is ignored for this long, so a click already on its way when the card appears cannot approve.
    static let confirmDelay: TimeInterval = 0.5

    private var shownAt: TimeInterval?
    private var isAnswered = false

    /// Starts the delay, or starts it again when the card is shown again or its text changes.
    func cardShown(at now: TimeInterval) {
        shownAt = now
    }

    /// True for the first answer only. An early Confirm is refused and does not count as an answer.
    /// - Parameter time: When the user answered, which may be well before the app got round to handling it.
    func accepts(_ answer: Answer, at time: TimeInterval) -> Bool {
        guard !isAnswered else { return false }
        if answer == .confirm {
            guard let shownAt, time - shownAt >= Self.confirmDelay else { return false }
        }
        isAnswered = true
        return true
    }
}

/// Sizes and limits for the card's text.
enum ConfirmationLayout {
    static let contentWidth: CGFloat = 344
    static let scrollHeight: CGFloat = 160
    /// About seven lines of Latin text at `contentWidth`, or about twice that in wide scripts such as Chinese.
    /// Both fit on any screen. Anything longer scrolls.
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

    @FocusState private var isCardFocused: Bool
    @State private var gate = AnswerGate()
    let wording: ConfirmationCard.Wording
    let cancelTitle: String
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        FloatingPanel(accessibilityLabel: "Confirmation") {
            VStack(alignment: .leading, spacing: Spacing.large) {
                heading
                message
                buttons
            }
            .frame(width: ConfirmationLayout.contentWidth, alignment: .leading)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { answer(.cancel, at: Self.now) }
        .background { restingFocus }
        .defaultFocus($isCardFocused, true)
        .onAppear(perform: startAgain)
        .onChange(of: wording) { startAgain() }
        // A window that is hidden and shown again becomes key again, but its views do not appear again.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            gate.cardShown(at: Self.now)
        }
        .onKeyPress(keys: [.return, Self.keypadEnter]) { _ in .handled }
    }

    /// Holds the first focus. It sits behind the buttons, not around them, so hiding its focus ring leaves
    /// theirs visible. The edit interaction takes the focus whatever the keyboard navigation setting is.
    private var restingFocus: some View {
        Color.clear
            .focusable(interactions: .edit)
            .focusEffectDisabled()
            .focused($isCardFocused)
            .accessibilityHidden(true)
    }

    private func startAgain() {
        gate.cardShown(at: Self.now)
        isCardFocused = true
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// When the click or key press being handled was made. If the app was busy, that was some time ago.
    private static var eventTime: TimeInterval {
        min(NSApplication.shared.currentEvent?.timestamp ?? now, now)
    }

    /// Says who is asking, above the question itself. It never scrolls away.
    private var heading: some View {
        Label {
            Text("Swoop is asking first")
                .foregroundStyle(SwoopColor.secondaryText)
        } icon: {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(SwoopColor.warning)
        }
        .font(Typography.caption.weight(.semibold))
    }

    /// The title scrolls with the detail, because it may hold on-screen text of any length too.
    @ViewBuilder private var message: some View {
        if ConfirmationLayout.needsScrolling(wording.title + wording.detail) {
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
            Text(wording.title)
                .font(Typography.title)
                .foregroundStyle(SwoopColor.text)
                .accessibilityAddTraits(.isHeader)
            Text(wording.detail)
                .font(Typography.body)
                .foregroundStyle(SwoopColor.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        HStack(spacing: Spacing.medium) {
            Button(cancelTitle, role: .cancel) { answer(.cancel, at: Self.eventTime) }
                .buttonStyle(.swoopSecondary)
                .keyboardShortcut(ConfirmationCard.cancelShortcut)
            Button(wording.confirmTitle, role: wording.isDestructive ? .destructive : nil) {
                answer(.confirm, at: Self.eventTime)
            }
                .buttonStyle(.swoopPrimary)
                .keyboardShortcut(ConfirmationCard.confirmShortcut)
                // VoiceOver presses the button without an event, so the last event's time would be wrong.
                .accessibilityAction { answer(.confirm, at: Self.now) }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func answer(_ answer: AnswerGate.Answer, at time: TimeInterval) {
        guard gate.accepts(answer, at: time) else { return }
        switch answer {
        case .confirm: onConfirm()
        case .cancel: onCancel()
        }
    }
}
