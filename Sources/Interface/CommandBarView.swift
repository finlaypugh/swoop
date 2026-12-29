import SwiftUI
import SwoopDesign
import SwoopShared

/// The command bar: a small floating pill. At rest it is the field and the settings; while something is going
/// on, a line under the field says what. At most one main (filled) button is shown at a time.
///
/// Stop and the microphone stay in one place, whatever the status and however long the text below them: moving the
/// mouse towards them pauses the task, and the click must still land. So nothing that changes may be to their right.
struct CommandBarView: View {
    static let contentWidth: CGFloat = 460
    /// Longer status text scrolls.
    static let maximumCharacters = 400
    static let maximumLineBreaks = 6
    static let scrollHeight: CGFloat = 160
    private static let closeDiameter: CGFloat = 28

    @Bindable var model: AssistantViewModel
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        FloatingPanel(accessibilityLabel: "Swoop command bar", cornerRadius: Radius.pill) {
            VStack(alignment: .leading, spacing: Spacing.medium) {
                header
                status
                if let commands = model.commands { CommandRows(commands: commands) }
                settings
            }
            .frame(width: Self.contentWidth, alignment: .leading)
            .motion(value: model.statusLine)
            .motion(value: model.isListening)
            .motion(value: model.notices)
            .motion(value: model.commands)
            .motion(value: model.practiceNote)
        }
        .onExitCommand { model.escape() }
        .onAppear { isFieldFocused = true }
        .onChange(of: model.focusRequest) { isFieldFocused = true }
    }

    private var header: some View {
        HStack(spacing: Spacing.medium) {
            orb
            TextField("What should Swoop do?", text: $model.draft)
                .textFieldStyle(.plain)
                .font(Typography.command)
                .foregroundStyle(SwoopColor.text)
                .focused($isFieldFocused)
                .disabled(!model.canSubmit)
                .onSubmit { model.submit() }
                .accessibilityLabel("Command")
            mainButton
            MicrophoneButton(isOn: model.isListening) { model.toggleMicrophone() }
                .disabled(!model.canUseMicrophone)
            Button("Stop", role: .destructive) { model.stop() }
                .buttonStyle(.swoopSecondary)
                .disabled(!model.canPressStop)
            Button { model.close() } label: {
                Image(systemName: "xmark")
                    .font(Typography.caption.weight(.semibold))
                    .foregroundStyle(SwoopColor.secondaryText)
                    .frame(width: Self.closeDiameter, height: Self.closeDiameter)
                    .background(SwoopColor.secondaryText.opacity(0.12), in: Circle())
                    .contentShape(Circle())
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

    /// Nothing to report: no task, no result and no voice.
    private var isResting: Bool { model.status == .idle && !model.isListening && !model.isFinishing }

    private var orb: some View {
        let line = model.statusLine
        return StateOrb(symbol: isResting ? "cursorarrow.rays" : line.symbol, tone: line.tone, activity: activity)
    }

    private var activity: StateOrb.Activity {
        if model.isListening { return .listening }
        return model.isFinishing || model.status.isBusy ? .working : .still
    }

    @ViewBuilder private var status: some View {
        if !isResting {
            let line = model.statusLine
            let badge = ModelPicker.badge(choice: model.modelChoice, inUse: model.currentTier)
            HStack(alignment: .top, spacing: Spacing.medium) {
                if Self.needsScrolling(line.text) {
                    ScrollView { statusContent(line) }
                        // While listening, the newest words stay in view.
                        .defaultScrollAnchor(model.isListening ? .bottom : .top)
                        .id(model.isListening)
                        .frame(height: Self.scrollHeight)
                } else {
                    statusContent(line)
                }
                ModelBadge(name: badge.name, detail: badge.detail)
                    .fixedSize()
            }
            // Lines up with the text field.
            .padding(.leading, StateOrb.diameter + Spacing.medium)
            .transition(.opacity)
        }
        ForEach(model.notices, id: \.self) { notice in
            StatusRow(notice, tone: .warning)
        }
        if let note = model.practiceNote {
            StatusRow(note, tone: .warning, symbol: "eye")
        }
    }

    private func statusContent(_ line: StatusLine) -> some View {
        Group {
            if model.isListening {
                HeardText(line.text)
            } else {
                StatusText(line.text, tone: line.tone)
            }
        }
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
        .font(Typography.caption)
        .controlSize(.small)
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
            onConfirm: { model.answer(request, approved: true) },
            onCancel: { model.answer(request, approved: false) }
        )
        .padding(Spacing.extraLarge)
    }

    /// Everything Swoop asks about is risky, so every question has the warning style. Guessing from the
    /// button's label could miss one.
    static let isDestructive = true
}
