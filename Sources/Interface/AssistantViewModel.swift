import Observation
import SwoopShared

/// Things the view model asks of the windows and voice around it.
@MainActor
protocol ViewModelHost: AnyObject {
    /// Close the command bar.
    func dismissCommandBar()
    /// Give the keyboard back to the app in front, keeping the command bar visible.
    func releaseKeyboard()
    /// Show or hide the confirmation card.
    func confirmationChanged(_ request: ConfirmationRequest?)
    /// Throw away anything being recorded.
    func cancelVoice()
    func spokenRepliesChanged(_ on: Bool)
}

/// State of the command bar and menu, and the handling of every user action.
///
/// Approval rule: only `answer(_:approved:)` can approve a confirmation, and only the confirmation
/// card calls it, from a click or keyboard activation. Spoken text goes through `submitSpoken(_:)`,
/// which drops everything while a confirmation is pending, so a spoken "yes" never approves.
@MainActor
@Observable
public final class AssistantViewModel {
    public private(set) var status: AssistantStatus = .idle
    public private(set) var currentTier: ModelTier?
    public private(set) var availableTiers: [ModelTier] = []
    public private(set) var modelChoice: ModelChoice = .auto
    public private(set) var isPracticeMode = false
    public private(set) var speaksReplies = false
    /// The confirmation waiting for an answer, if any.
    public private(set) var pendingConfirmation: ConfirmationRequest?
    /// A problem to tell the user about, such as voice being unavailable.
    public private(set) var notice: String?
    public private(set) var isListening = false
    /// Words recognised so far while listening.
    private(set) var heard = ""
    /// What is typed in the command bar.
    var draft = ""
    /// Changes each time the text field should take focus.
    private(set) var focusRequest = 0

    @ObservationIgnored weak var delegate: AssistantControlling?
    @ObservationIgnored weak var host: ViewModelHost?
    @ObservationIgnored private var answeredID: ConfirmationRequest.ID?

    var statusLine: StatusLine { StatusLine.make(status: status, isListening: isListening, heard: heard) }
    var modelOptions: [ModelOption] { ModelPicker.options(available: availableTiers) }
    var canSubmit: Bool { status.acceptsCommands }
    var canStop: Bool { status.isTaskRunning }
    var canResume: Bool {
        if case .paused = status { return true }
        return false
    }

    // MARK: From the App

    func apply(status: AssistantStatus) {
        if status != self.status { notice = nil }
        self.status = status
        let request = status.confirmation
        let next = request?.id == answeredID ? nil : request
        if next != nil {
            host?.cancelVoice()
        }
        setConfirmation(next)
        if status.isBusy { host?.releaseKeyboard() }
    }

    func apply(tier: ModelTier) {
        currentTier = tier
    }

    func apply(availableTiers tiers: [ModelTier]) {
        availableTiers = tiers
        if case .fixed(let tier) = modelChoice, !tiers.isEmpty, !tiers.contains(tier) {
            setModelChoice(.auto)
        }
    }

    /// Sets saved preferences at launch, without calling the delegate.
    func restore(modelChoice: ModelChoice, practiceMode: Bool, speaksReplies: Bool) {
        self.modelChoice = modelChoice
        isPracticeMode = practiceMode
        self.speaksReplies = speaksReplies
    }

    // MARK: Voice

    func apply(listening: Bool, heard: String) {
        isListening = listening
        self.heard = heard
        if listening { notice = nil }
    }

    func showNotice(_ text: String) {
        notice = text
    }

    /// Sends what the user said. It can never answer a confirmation.
    func submitSpoken(_ text: String) {
        guard pendingConfirmation == nil else { return }
        guard canSubmit else {
            notice = "A task is running. Stop it before giving a new command."
            return
        }
        send(text)
    }

    // MARK: From the user

    func submit() {
        guard canSubmit, send(draft) else { return }
        draft = ""
    }

    @discardableResult
    private func send(_ text: String) -> Bool {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return false }
        notice = nil
        currentTier = nil
        host?.releaseKeyboard()
        delegate?.submit(command)
        return true
    }

    /// Escape: stops a running task, otherwise closes the command bar.
    func escape() {
        host?.cancelVoice()
        if let request = pendingConfirmation {
            answer(request.id, approved: false)
        } else if canStop {
            stop()
        } else {
            host?.dismissCommandBar()
        }
    }

    /// Answers the confirmation on screen. Stale and repeated answers are ignored.
    func answer(_ id: ConfirmationRequest.ID, approved: Bool) {
        guard pendingConfirmation?.id == id else { return }
        answeredID = id
        // The card goes first, so the keyboard is back with the target app before anything runs.
        setConfirmation(nil)
        delegate?.confirm(id, approved: approved)
    }

    func stop() {
        host?.cancelVoice()
        if let request = pendingConfirmation { answer(request.id, approved: false) }
        delegate?.stop()
    }

    func resume() {
        guard canResume else { return }
        host?.releaseKeyboard()
        delegate?.resume()
    }

    func setModelChoice(_ choice: ModelChoice) {
        if case .fixed(let tier) = choice, !availableTiers.contains(tier) { return }
        guard choice != modelChoice else { return }
        modelChoice = choice
        currentTier = nil
        delegate?.setModelChoice(choice)
    }

    func setPracticeMode(_ on: Bool) {
        guard on != isPracticeMode else { return }
        isPracticeMode = on
        delegate?.setPracticeMode(on)
    }

    func setSpeaksReplies(_ on: Bool) {
        speaksReplies = on
        host?.spokenRepliesChanged(on)
    }

    func requestFocus() {
        focusRequest += 1
    }

    private func setConfirmation(_ request: ConfirmationRequest?) {
        guard request != pendingConfirmation else { return }
        pendingConfirmation = request
        host?.confirmationChanged(request)
    }
}
