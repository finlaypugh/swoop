import SwiftUI

/// A small round sign of what Swoop is doing. When the microphone is on it is filled and ringed, so it looks
/// unlike every other state.
///
/// It is decoration to VoiceOver: put the same news in words beside it.
public struct StateOrb: View {
    public enum Activity: Equatable, Sendable {
        /// Nothing is going on.
        case still
        /// Swoop is working something out or acting.
        case working
        /// The microphone is on.
        case listening
    }

    public nonisolated static let diameter: CGFloat = 32

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let symbol: String
    private let tone: StatusTone
    private let activity: Activity

    /// - Parameter symbol: An SF Symbol. Nil, or a name that does not exist, uses the tone's symbol.
    public init(symbol: String?, tone: StatusTone = .neutral, activity: Activity = .still) {
        self.symbol = StatusRow.resolvedSymbol(symbol, tone: tone)
        self.tone = tone
        self.activity = activity
    }

    public var body: some View {
        let isListening = activity == .listening
        ZStack {
            if isListening { ring }
            Circle()
                .fill(isListening ? SwoopColor.accentFill : tone.color.opacity(0.14))
            AdaptiveBorder(shape: Circle(), onlyWhenIncreased: true)
            Image(systemName: isListening ? "mic.fill" : symbol)
                .font(Typography.body.weight(.semibold))
                .foregroundStyle(isListening ? Color.white : tone.color)
                .symbolEffect(.pulse, isActive: activity == .working && !reduceMotion)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .accessibilityHidden(true)
    }

    /// Stays still when Reduce Motion is on, and is still there.
    @ViewBuilder private var ring: some View {
        let circle = Circle()
            .stroke(SwoopColor.accent, lineWidth: 2)
            .padding(-Spacing.small)
        if reduceMotion {
            circle
        } else {
            circle.phaseAnimator([false, true]) { content, isWide in
                content
                    .scaleEffect(isWide ? 1.08 : 0.96)
                    .opacity(isWide ? 0.35 : 1)
            } animation: { _ in
                Motion.breathing
            }
        }
    }
}

/// A line saying what Swoop is doing, for beside a `StateOrb`. VoiceOver hears the tone as it does for a
/// `StatusRow`.
public struct StatusText: View {
    private let text: String
    private let tone: StatusTone

    public init(_ text: String, tone: StatusTone = .neutral) {
        self.text = text
        self.tone = tone
    }

    public var body: some View {
        Text(text)
            .font(Typography.body)
            .foregroundStyle(SwoopColor.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(tone.spoken(text))
    }
}

/// The user's words as they are recognised, under a plain statement that the microphone is on.
public struct HeardText: View {
    private let words: String

    public init(_ words: String) {
        self.words = words
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            Text("Microphone on")
                .font(Typography.caption.weight(.semibold))
                .foregroundStyle(SwoopColor.secondaryText)
            Text(words)
                .font(Typography.command)
                .foregroundStyle(SwoopColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenLabel(words))
    }

    static func spokenLabel(_ words: String) -> String {
        "Microphone on. \(words)"
    }
}
