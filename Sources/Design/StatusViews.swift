import AppKit
import SwiftUI

/// What a status means. Shown by colour and symbol, never colour alone. VoiceOver also says "Warning" or
/// "Error" first; neutral and success are read as plain text, so the text itself must say what happened.
public enum StatusTone: CaseIterable, Sendable {
    case neutral, success, warning, danger

    public var color: Color {
        switch self {
        case .neutral: return SwoopColor.secondaryText
        case .success: return SwoopColor.success
        case .warning: return SwoopColor.warning
        case .danger: return SwoopColor.danger
        }
    }

    /// The SF Symbol used when the row is not given its own.
    public var defaultSymbol: String {
        switch self {
        case .neutral: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "xmark.octagon.fill"
        }
    }

    /// `text` as VoiceOver should read it.
    func spoken(_ text: String) -> String {
        switch self {
        case .neutral, .success: return text
        case .warning: return "Warning: \(text)"
        case .danger: return "Error: \(text)"
        }
    }
}

/// An SF Symbol and a line of text.
public struct StatusRow: View {
    private let text: String
    private let tone: StatusTone
    private let symbol: String

    /// - Parameter symbol: An SF Symbol to use instead of the tone's own. Choose one that fits the tone.
    ///   A name that does not exist falls back to the tone's symbol.
    public init(_ text: String, tone: StatusTone = .neutral, symbol: String? = nil) {
        self.text = text
        self.tone = tone
        self.symbol = Self.resolvedSymbol(symbol, tone: tone)
    }

    static func resolvedSymbol(_ symbol: String?, tone: StatusTone) -> String {
        guard let symbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil else {
            return tone.defaultSymbol
        }
        return symbol
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.medium) {
            Image(systemName: symbol)
                .foregroundStyle(tone.color)
            Text(text)
                .foregroundStyle(SwoopColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Typography.body)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tone.spoken(text))
    }
}

/// Shows which model is answering, such as "Haiku" with the detail "Auto".
public struct ModelBadge: View {
    private let name: String
    private let detail: String?

    public init(name: String, detail: String? = nil) {
        self.name = name
        self.detail = detail?.nilIfBlank
    }

    public var body: some View {
        HStack(spacing: Spacing.small) {
            // Decoration only: the name carries the meaning.
            Image(systemName: "sparkles")
                .foregroundStyle(SwoopColor.accent)
            Text(name)
                .fontWeight(.medium)
                .foregroundStyle(SwoopColor.text)
            if let detail {
                Text(detail)
                    .foregroundStyle(SwoopColor.secondaryText)
            }
        }
        .font(Typography.caption)
        .lineLimit(1)
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, Spacing.small)
        .overlay { AdaptiveBorder(shape: Capsule()) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenLabel(name: name, detail: detail))
    }

    static func spokenLabel(name: String, detail: String?) -> String {
        guard let detail = detail?.nilIfBlank else { return "Model: \(name)" }
        return "Model: \(name), \(detail)"
    }
}
