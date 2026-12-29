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
    /// A task is running and asks nothing. The same, unless the user keeps talking while commands are carried out.
    func taskIsRunning()
    /// The microphone button was clicked.
    func toggleMicrophone()
    func spokenRepliesChanged(_ on: Bool)
    /// Make sure the user learns about a new notice.
    func noticeShown(_ text: String)
}

/// State of the command bar and menu, and the handling of every user action.
///
/// Approval rule: only `answer(_:approved:)` can approve a confirmation, and only the confirmation card's
/// main button calls it with `approved: true`. Escape, Stop and shutting down call it too, always to refuse.
/// Spoken text goes through `submitSpoken(_:)`, which drops everything while a confirmation is pending, so a
/// spoken "yes" never approves.
@MainActor
@Observable
public final class AssistantViewModel {
    static let notReadyNotice = "Swoop is not ready yet, so nothing was done. Try again in a moment."
    static let runningNotice = "A task is running. Stop it before giving a new command."
    static let pausedNotice = "A task is paused. Resume or stop it before giving a new command."

    public private(set) var status: AssistantStatus = .idle
    public private(set) var currentTier: ModelTier?
    public private(set) var availableTiers: [ModelTier] = []
    public private(set) var modelChoice: ModelChoice = .auto
    /// Whether practice mode is in effect right now.
    public private(set) var isPracticeMode = false
    /// The user turned practice mode off during a task. It stays in effect until the next task starts.
    public private(set) var isPracticeModeEnding = false
    public private(set) var speaksReplies = false
    /// The confirmation waiting for an answer, if any.
    public private(set) var pendingConfirmation: ConfirmationRequest?
    /// The microphone is on.
    public private(set) var isListening = false
    /// The microphone is off and the last words are being worked out.
    private(set) var isFinishing = false
    /// Words recognised so far while listening.
    private(set) var heard = ""
    /// The user can give one command after another without waiting. Off at every start.
    public private(set) var keepsTalking = false
    /// What was said while the user keeps talking. Nil when there is nothing to show.
    private(set) var commands: KeepTalkingView?
    /// This recording takes one command after another, whatever the switch says by now.
    var isKeepingTalk = false
    /// What is typed in the command bar.
    var draft = ""
    /// Changes each time the text field should take focus.
    private(set) var focusRequest = 0
    /// Goes away at the next status change.
    private var passingNotice: String?
    /// The talk key does not work. Stays until it does.
    private(set) var holdKeyNotice: String?
    /// Practice mode was turned on during a step, which may still finish.
    private var isStepFinishing = false

    @ObservationIgnored weak var delegate: AssistantControlling?
    @ObservationIgnored weak var host: ViewModelHost?
    @ObservationIgnored private var answered: ConfirmationRequest?
    /// A command was sent and the App has not shown a status since.
    @ObservationIgnored private var isTaskRequested = false
    /// Speech that was put in `draft` for checking, to tell it from typed text.
    @ObservationIgnored private var unsentSpeech: String?

    /// A problem to tell the user about, such as voice being unavailable.
    public var notice: String? { passingNotice ?? holdKeyNotice }
    var notices: [String] { [passingNotice, holdKeyNotice].compactMap { $0 } }

    var statusLine: StatusLine {
        StatusLine.make(
            status: status, isListening: isListening, heard: isKeepingTalk ? commands?.pending ?? "" : heard,
            isFinishing: isFinishing)
    }
    var modelOptions: [ModelOption] { ModelPicker.options(available: availableTiers, choice: modelChoice) }
    /// Some spoken commands are not done yet.
    private var hasOpenCommands: Bool { commands?.isOpen == true }
    var canSubmit: Bool { status.acceptsCommands && !hasOpenCommands }
    var canStop: Bool { status.isTaskRunning || hasOpenCommands }
    /// Stop also throws away what is being said, with no task running.
    var canPressStop: Bool { canStop || isListening || isFinishing }
    /// While a question is up the microphone stays off, so that nothing said can be taken for an answer.
    var canUseMicrophone: Bool { pendingConfirmation == nil }
    var canResume: Bool {
        if case .paused = status { return true }
        return false
    }
    /// Whether the command bar may have the keyboard. Never while Swoop may be typing into another app, nor
    /// between a question and what the App does with the answer.
    var allowsKeyboard: Bool { !status.isBusy && status.confirmation == nil }

    var isPracticeSwitchOn: Bool { isPracticeMode && !isPracticeModeEnding }
    var practiceNote: String? {
        guard isPracticeMode else { return nil }
        if isPracticeModeEnding { return "Practice mode stays on until your next task starts." }
        if isStepFinishing { return "Practice mode is on. A step that had already started may still finish." }
        return "Practice mode is on. Nothing will be sent to your Mac."
    }
    private var isTaskUnderWay: Bool { isTaskRequested || canStop || isKeepingTalk }

    // MARK: From the App

    func apply(status: AssistantStatus) {
        if status != self.status {
            passingNotice = nil
            isStepFinishing = false
        }
        isTaskRequested = false
        self.status = status
        // The microphone never stays on for a question, so that nothing said can be taken for an answer.
        if status.confirmation != nil {
            host?.cancelVoice()
        } else if status.isTaskRunning {
            host?.taskIsRunning()
        }
        let request = status.confirmation
        setConfirmation(request == answered ? nil : request)
        if status.isBusy { host?.releaseKeyboard() }
    }

    func apply(tier: ModelTier) {
        currentTier = tier
    }

    func apply(availableTiers tiers: [ModelTier]) {
        availableTiers = tiers
        if case .fixed(let tier) = modelChoice, !tiers.isEmpty, !tiers.contains(tier) {
            setModelChoice(.auto)
            notify("\(tier.displayName) is not available right now, so the model is set to Auto.")
        }
    }

    /// Sets saved preferences at launch, without calling the delegate.
    func restore(modelChoice: ModelChoice, practiceMode: Bool, speaksReplies: Bool) {
        self.modelChoice = modelChoice
        isPracticeMode = practiceMode
        isPracticeModeEnding = false
        self.speaksReplies = speaksReplies
    }

    /// Refuses the question on screen, if there is one.
    func refuseConfirmation() {
        if let request = pendingConfirmation { answer(request, approved: false) }
    }

    // MARK: Notices

    /// Shows a notice, opens the command bar and reads the notice out.
    func notify(_ text: String) {
        passingNotice = text
        host?.noticeShown(text)
    }

    func setHoldKeyNotice(_ text: String?) {
        guard text != holdKeyNotice else { return }
        holdKeyNotice = text
        if let text { host?.noticeShown(text) }
    }

    /// Tells the user why a new command is not taken right now.
    func explainRefusal() {
        notify(canResume ? Self.pausedNotice : Self.runningNotice)
    }

    // MARK: Keep talking

    static let keepTalkingNotice = "While you talk, Swoop already sends finished commands and the screen to Claude and "
        + "carries them out. Anything risky or unclear waits until you have finished."

    func setKeepsTalking(_ on: Bool) {
        guard on != keepsTalking else { return }
        keepsTalking = on
        if on { notify(Self.keepTalkingNotice) }
    }

    func apply(commands: KeepTalkingView?) {
        self.commands = commands
    }

    /// The list of an earlier recording says nothing about the next task.
    private func forgetFinishedCommands() {
        if !hasOpenCommands { commands = nil }
    }

    /// The microphone is about to come on for new commands. Practice mode that was turned off during a task ends now,
    /// unless something is still under way, as it does before a typed command.
    func endPracticeModeIfDue() {
        guard isPracticeModeEnding, !isTaskUnderWay, let delegate else { return }
        isPracticeModeEnding = false
        isPracticeMode = false
        delegate.setPracticeMode(false)
    }

    // MARK: Voice

    func apply(voice: VoiceActivity) {
        switch voice {
        case .off:
            (isListening, isFinishing, heard) = (false, false, "")
            isKeepingTalk = false
        case .listening(let words):
            // Only at the start: a notice that arrives while listening must stay to be seen.
            if !isListening {
                passingNotice = nil
                if !isKeepingTalk { forgetFinishedCommands() }
            }
            (isListening, isFinishing, heard) = (true, false, words)
        case .finishing:
            (isListening, isFinishing) = (false, true)
        }
    }

    /// Sends what the user said. It can never answer a confirmation. True if it was sent.
    @discardableResult
    func submitSpoken(_ text: String) -> Bool {
        guard pendingConfirmation == nil else { return false }
        guard canSubmit else {
            keepForChecking(text)
            explainRefusal()
            return false
        }
        guard send(text) else {
            keepForChecking(text)
            return false
        }
        // The user said it again in full, so the unfinished version is of no use.
        if draft == unsentSpeech { draft = "" }
        unsentSpeech = nil
        return true
    }

    /// What was said while a task was under way: "stop" stops it, "continue" or "resume" goes on with it, and any
    /// other words take its place. It can never answer a confirmation. True if it was dealt with.
    func submitOverTask(_ text: String) -> Bool {
        guard pendingConfirmation == nil else { return false }
        var said = text.lowercased().split { !$0.isLetter }.filter { $0 != "please" }
        // "no, stop it" and "actually, cancel" mean what follows the first words.
        while let first = said.first, first == "no" || first == "actually" { said.removeFirst() }
        switch said.joined(separator: " ") {
        case "stop", "stop it", "stop that", "cancel", "cancel it", "cancel that", "never mind", "nevermind":
            if canStop { stop() }
        case "", "wait", "pause", "hold on", "um", "uh", "er":
            // The task stays as it is, held by the talk key.
            break
        case "continue", "resume":
            if canResume { resume() }
        default:
            // The task may have ended while the user was speaking.
            guard canStop else { return submitSpoken(text) }
            guard send(text) else {
                keepForChecking(text)
                return false
            }
            if draft == unsentSpeech { draft = "" }
            unsentSpeech = nil
        }
        return true
    }

    /// Puts speech that was not sent in the text field, after anything typed there.
    func keepForChecking(_ text: String) {
        if draft.isEmpty || draft == unsentSpeech {
            draft = text
            unsentSpeech = text
        } else {
            draft += " " + text
            unsentSpeech = nil
        }
    }

    // MARK: From the user

    func toggleMicrophone() {
        guard canUseMicrophone else { return }
        host?.toggleMicrophone()
    }

    func submit() {
        guard canSubmit, send(draft) else { return }
        draft = ""
        unsentSpeech = nil
    }

    private func send(_ text: String) -> Bool {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return false }
        guard let delegate = readyDelegate() else { return false }
        passingNotice = nil
        currentTier = nil
        host?.cancelVoice()
        host?.releaseKeyboard()
        if isPracticeModeEnding {
            isPracticeModeEnding = false
            isPracticeMode = false
            delegate.setPracticeMode(false)
        }
        isTaskRequested = true
        // Commands that are still under way are shown again by the App, with this one among them.
        commands = nil
        delegate.submit(command)
        return true
    }

    /// Escape: refuses a question, stops a running task, or otherwise closes the command bar.
    func escape() {
        host?.cancelVoice()
        if pendingConfirmation != nil {
            refuseConfirmation()
        } else if canStop {
            stop()
        } else {
            host?.dismissCommandBar()
        }
    }

    /// Closes the command bar. A running task goes on.
    func close() {
        // The microphone must not be on with nothing on screen to show it.
        host?.cancelVoice()
        host?.dismissCommandBar()
    }

    /// Answers the confirmation on screen. Stale and repeated answers are ignored, and so is an answer to other
    /// wording under the same id.
    func answer(_ request: ConfirmationRequest, approved: Bool) {
        guard request == pendingConfirmation else { return }
        // The card goes first and the command bar gives up the keyboard, so the target app has it back
        // before anything runs.
        setConfirmation(nil)
        host?.releaseKeyboard()
        guard let delegate = readyDelegate() else { return }
        answered = request
        delegate.confirm(request.id, approved: approved)
    }

    func stop() {
        host?.cancelVoice()
        refuseConfirmation()
        readyDelegate()?.stop()
    }

    func resume() {
        guard canResume, let delegate = readyDelegate() else { return }
        host?.taskIsRunning()
        host?.releaseKeyboard()
        delegate.resume()
    }

    func setModelChoice(_ choice: ModelChoice) {
        if case .fixed(let tier) = choice, !availableTiers.contains(tier) { return }
        guard choice != modelChoice else { return }
        modelChoice = choice
        currentTier = nil
        delegate?.setModelChoice(choice)
    }

    /// Turning practice mode on takes effect at once. Turning it off during a task waits for the next task, so
    /// a run the user is only watching never becomes real.
    func setPracticeMode(_ on: Bool) {
        guard on != isPracticeSwitchOn else { return }
        if on, isPracticeModeEnding {
            isPracticeModeEnding = false
        } else if !on, isTaskUnderWay {
            isPracticeModeEnding = true
        } else if let delegate = readyDelegate() {
            isStepFinishing = on && isTaskUnderWay
            isPracticeMode = on
            delegate.setPracticeMode(on)
        }
    }

    func setSpeaksReplies(_ on: Bool) {
        guard on != speaksReplies else { return }
        speaksReplies = on
        host?.spokenRepliesChanged(on)
    }

    func requestFocus() {
        focusRequest += 1
    }

    /// The delegate, or nil after telling the user that there is none.
    private func readyDelegate() -> AssistantControlling? {
        if delegate == nil { notify(Self.notReadyNotice) }
        return delegate
    }

    private func setConfirmation(_ request: ConfirmationRequest?) {
        guard request != pendingConfirmation else { return }
        pendingConfirmation = request
        host?.confirmationChanged(request)
    }
}
