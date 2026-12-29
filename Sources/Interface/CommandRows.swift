import SwiftUI
import SwoopDesign

/// The commands the user has given while they keep talking, and what became of each.
struct CommandRows: View {
    let commands: KeepTalkingView

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.small) {
            ForEach(commands.shownRows) { row in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.medium) {
                    Image(systemName: row.state.symbol)
                        .foregroundStyle(Self.color(row.state))
                    Text(row.text)
                        .foregroundStyle(row.state.isOver ? SwoopColor.secondaryText : SwoopColor.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Spacing.medium)
                    Text(row.state.label)
                        .foregroundStyle(SwoopColor.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(row.text). \(row.state.label)")
            }
            if commands.hiddenCount > 0 {
                Text("And \(commands.hiddenCount) more")
                    .foregroundStyle(SwoopColor.secondaryText)
            }
            if let note = commands.note {
                StatusRow(note, tone: .warning)
            }
        }
        .font(Typography.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spoken commands")
    }

    private static func color(_ state: SpokenCommandRow.State) -> Color {
        switch state {
        case .waiting, .waitingForEnd, .doing: return SwoopColor.secondaryText
        case .done: return SwoopColor.success
        case .notDone: return SwoopColor.warning
        }
    }
}
