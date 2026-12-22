import SwiftUI
import SwoopDesign
import SwoopShared

/// The command bar. At most one main (filled) button is shown at a time.
///
/// Stop stays in one place, whatever the status and however long the text below it: moving the mouse towards
/// it pauses the task, and the click must still land on Stop.
struct CommandBarView: View {
    static let contentWidth: CGFloat = 488
    /// Longer status text scrolls.
    static let maximumCharacters = 400
    static let maximumLineBreaks = 6
    static let scrollHeight: CGFloat = 160

    @Bindable var model: AssistantViewModel
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        FloatingPanel(accessibilityLabel: "Swoop command bar") {
            VStack(alignment: .leading, spacing: Spacing.large) {
                header
                status
                settings
            }
            .frame(width: Self.contentWidth, alignment: .leading)
            .motion(value: model.statusLine)
            .motion(value: model.practiceNote)
        }
        .onExitCommand { model.escape() }
        .onAppear { isFieldFocused = true }
        .onChange(of: model.focusRequest) { isFieldFocused = true }
    }

    private var header: some View {
        HStack(spacing: Spacing.medium) {
            TextField("What should Swoop do?", text: $model.draft)
                .textFieldStyle(.plain)
                .font(Typography.command)
                .foregroundStyle(SwoopColor.text)
                .focused($isFieldFocused)
                .disabled(!model.canSubmit)
                .onSubmit { model.submit() }
                .accessibilityLabel("Command")
            mainButton
            Button("Stop", role: .destructive) { model.stop() }
                .buttonStyle(.swoopSecondary)
                .disabled(!model.canStop)
            Button { model.close() } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(SwoopColor.secondaryText)
                    .padding(Spacing.small)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close command bar")
        }
    }

    /// Nothing while a task runs. During a question, the confirmation card holds the main action.
    @ViewBuilder private var mainButton: some View {
        if model.canResume {
            Button("Resume") { model.resume() }
                .buttonStyle(.swoopPrimary)
        } else if model.canSubmit {
            Button("Go") { model.submit() }
                .buttonStyle(.swoopPrimary)
                .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private var status: some View {
        let line = model.statusLine
        let badge = ModelPicker.badge(choice: model.modelChoice, inUse: model.currentTier)
        HStack(alignment: .top, spacing: Spacing.medium) {
            if Self.needsScrolling(line.text) {
                ScrollView { statusRow(line) }
                    .frame(height: Self.scrollHeight)
            } else {
                statusRow(line)
            }
            ModelBadge(name: badge.name, detail: badge.detail)
                .fixedSize()
        }
        ForEach(model.notices, id: \.self) { notice in
            StatusRow(notice, tone: .warning)
        }
        if let note = model.practiceNote {
            StatusRow(note, tone: .warning, symbol: "eye")
        }
    }

    private func statusRow(_ line: StatusLine) -> some View {
        StatusRow(line.text, tone: line.tone, symbol: line.symbol)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func needsScrolling(_ text: String) -> Bool {
        text.count > maximumCharacters || text.filter(\.isNewline).count > maximumLineBreaks
    }

    private var settings: some View {
        HStack(spacing: Spacing.large) {
            Picker("Model", selection: choice) {
                ForEach(model.modelOptions) { option in
                    Text(option.title).tag(option.choice.tag)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityHint("Auto starts with the cheapest model. Fable may cost extra.")
            Toggle("Practice mode", isOn: practice)
                .toggleStyle(.switch)
                .accessibilityHint("Shows what Swoop would do without doing it")
            Spacer(minLength: 0)
        }
        .font(Typography.body)
    }

    private var choice: Binding<String> {
        Binding(
            get: { model.modelChoice.tag },
            set: { tag in
                if let option = model.modelOptions.first(where: { $0.choice.tag == tag }) {
                    model.setModelChoice(option.choice)
                }
            }
        )
    }

    private var practice: Binding<Bool> {
        Binding(get: { model.isPracticeSwitchOn }, set: { model.setPracticeMode($0) })
    }
}

extension ModelChoice {
    /// A hashable stand-in, for the picker's selection.
    var tag: String {
        switch self {
        case .auto: return "auto"
        case .fixed(let tier): return tier.rawValue
        }
    }
}

/// The confirmation card, wired to the view model.
struct ConfirmationView: View {
    let model: AssistantViewModel
    let request: ConfirmationRequest

    var body: some View {
        ConfirmationCard(
            requestID: request.id,
            title: request.title,
            detail: request.detail,
            confirmTitle: request.confirmLabel,
            isDestructive: Self.isDestructive,
            onConfirm: { model.answer(request.id, approved: true) },
            onCancel: { model.answer(request.id, approved: false) }
        )
        .padding(Spacing.extraLarge)
    }

    /// Everything Swoop asks about is risky, so every question has the warning style. Guessing from the
    /// button's label could miss one.
    static let isDestructive = true
}
