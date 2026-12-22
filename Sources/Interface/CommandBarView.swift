import SwiftUI
import SwoopDesign
import SwoopShared

/// The command bar. At most one main (filled) button is shown at a time.
struct CommandBarView: View {
    static let contentWidth: CGFloat = 488

    @Bindable var model: AssistantViewModel
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        FloatingPanel(accessibilityLabel: "Swoop command bar") {
            VStack(alignment: .leading, spacing: Spacing.large) {
                header
                status
                controls
            }
            .frame(width: Self.contentWidth, alignment: .leading)
            .motion(value: model.statusLine)
            .motion(value: model.isPracticeMode)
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
            let badge = ModelPicker.badge(choice: model.modelChoice, inUse: model.currentTier)
            ModelBadge(name: badge.name, detail: badge.detail)
        }
    }

    @ViewBuilder private var status: some View {
        let line = model.statusLine
        StatusRow(line.text, tone: line.tone, symbol: line.symbol)
            .lineLimit(4)
        if let notice = model.notice {
            StatusRow(notice, tone: .warning)
        }
        if model.isPracticeMode {
            StatusRow("Practice mode is on. Nothing will be clicked or typed.", tone: .warning, symbol: "eye")
        }
    }

    private var controls: some View {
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
            buttons
        }
        .font(Typography.body)
    }

    @ViewBuilder private var buttons: some View {
        if model.canResume {
            Button("Stop") { model.stop() }
                .buttonStyle(.swoopSecondary)
            Button("Resume") { model.resume() }
                .buttonStyle(.swoopPrimary)
        } else if model.pendingConfirmation != nil {
            // The confirmation card holds the main action.
            Button("Stop") { model.stop() }
                .buttonStyle(.swoopSecondary)
        } else if model.canStop {
            Button("Stop") { model.stop() }
                .buttonStyle(.swoopPrimary)
        } else {
            Button("Go") { model.submit() }
                .buttonStyle(.swoopPrimary)
                .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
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
        Binding(get: { model.isPracticeMode }, set: { model.setPracticeMode($0) })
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
            title: request.title,
            detail: request.detail,
            confirmTitle: request.confirmLabel,
            isDestructive: Self.isDestructive(request),
            onConfirm: { model.answer(request.id, approved: true) },
            onCancel: { model.answer(request.id, approved: false) }
        )
        .padding(Spacing.extraLarge)
    }

    static func isDestructive(_ request: ConfirmationRequest) -> Bool {
        let label = request.confirmLabel.lowercased()
        return ["delete", "quit", "pay"].contains { label.hasPrefix($0) }
    }
}
