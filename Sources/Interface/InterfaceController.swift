import AppKit
import SwoopShared

/// Swoop's user interface. Create one, set `delegate`, then call `start()`.
///
/// Only a click or keyboard activation on the confirmation card approves an action; speech never
/// does. While a card is up, `isShowingConfirmation` is true, and the talk key and microphone button do nothing.
///
/// What the App must do:
/// - Send no synthetic input while `isShowingConfirmation` is true. `onConfirmationShowingChanged(true)` comes
///   before the card is on screen, and `(false)` after it is gone but before `confirm(_:approved:)`.
/// - For each click: `showMarker`, click, then `hideMarker`. Until then the command bar keeps out of the way.
///   Hiding the marker before the click could put the bar under it.
/// - Answer every `submit`, `confirm`, `stop` and `resume` with a new status.
/// - Give every `ConfirmationRequest` a new id. A request equal to the one last answered is not shown again.
/// - Call `cancelButtonMicrophone()` on double Escape: no key is held then, so nothing else would turn it off.
/// - Pass the user's keyboard events through a `HoldKeyFilter` before treating them as an interruption.
/// - Before quitting, call `shutdown()` while `delegate` is still set. It refuses a question on screen.
@MainActor
public final class InterfaceController: AssistantPresenting {
    public let model: AssistantViewModel
    public let holdKey: HoldKey

    /// Receives the user's commands. Held weakly.
    public var delegate: AssistantControlling? {
        get { model.delegate }
        set { model.delegate = newValue }
    }

    /// Called just before a confirmation card appears, and just after it goes away.
    public var onConfirmationShowingChanged: ((Bool) -> Void)?
    public var isShowingConfirmation: Bool { model.pendingConfirmation != nil }
    /// Called when the user turns spoken replies on or off, so that it can be saved.
    public var onSpokenRepliesChanged: ((Bool) -> Void)?

    private let windows: InterfaceWindows
    private let speaker: SpeechSpeaking
    private let hotKey: HotKeyRegistering
    private let voice: VoiceSession
    private let permissions: PermissionsMenuEntry?
    private var menuBar: MenuBarController?
    /// The update entry in the menu, if the App can update itself. Set before `start()`.
    public var updateEntry: PermissionsMenuEntry?
    /// How long the last task took, for the menu. Read each time the menu opens.
    public var timingTitle: (@MainActor () -> String?)?
    /// Called when the talk key is let go of, or the microphone button is clicked off.
    public var onTalkKeyReleased: (() -> Void)?
    /// Called once what was said has been dealt with, whether or not it was a request.
    public var onSpokenHandled: (() -> Void)?
    /// Takes in what is said while the user keeps talking. Without it the menu does not offer that. Held weakly.
    public weak var keepTalking: (any KeepTalkingHandling)?
    private(set) var lockWatcher: LockWatcher?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var isStarted = false
    /// After `shutdown()` nothing opens a window again.
    private var isShutDown = false
    /// The user closed the command bar during this task, so its next steps do not open it again.
    private var isBarClosedForTask = false
    /// The talk key went down, or the microphone was clicked on, while a task was under way.
    private var isTalkingOver = false
    /// The task is being held for what the user says, so its pause is not read out into the microphone.
    private var isHoldingTask = false
    /// What to read out once the microphone is off: the last few only, because it can stay on for long.
    private var heldAnnouncements: [String] = []

    /// The interface with real windows, microphone and hot key. Nothing prompts for permission
    /// until the talk key is first held.
    public convenience init(permissions: PermissionsMenuEntry, holdKey: HoldKey = .standard) {
        let model = AssistantViewModel()
        self.init(
            model: model,
            windows: AppKitWindows(model: model),
            speech: AppleSpeechRecognizer(),
            speaker: SystemSpeaker(),
            hotKey: CarbonHotKey(),
            holdKey: holdKey,
            permissions: permissions
        )
    }

    init(
        model: AssistantViewModel,
        windows: InterfaceWindows,
        speech: SpeechRecognizing,
        speaker: SpeechSpeaking,
        hotKey: HotKeyRegistering,
        holdKey: HoldKey = .standard,
        permissions: PermissionsMenuEntry? = nil
    ) {
        self.model = model
        self.windows = windows
        self.speaker = speaker
        self.hotKey = hotKey
        self.holdKey = holdKey
        self.permissions = permissions
        voice = VoiceSession(speech: speech)
        model.host = self
        voice.onActivity = { [weak self] activity in self?.voiceChanged(activity) }
        voice.onTranscript = { [weak self] text in self?.send(spoken: text) ?? false }
        voice.mayRunUnfinished = { [weak model] text in model?.delegate?.mayRunUnfinished(text) ?? false }
        voice.onUnfinishedText = { [weak model] text in model?.keepForChecking(text) }
        voice.onNotice = { [weak model] text in model?.notify(text) }
        voice.onBegan = { [weak model] in model?.delegate?.voiceBegan() }
        voice.onHeard = { [weak model] text in model?.delegate?.voiceHeard(text) }
        voice.keepsTalking = { [weak self] in self?.isKeepTalkingOn ?? false }
        voice.onTalkBegan = { [weak self] source in self?.keepTalking?.talkBegan(from: source) }
        voice.onTalkHeard = { [weak self] speech in self?.keepTalking?.talkHeard(speech) }
        voice.onTalkEnded = { [weak self] end in self?.keepTalking?.talkEnded(end) }
        voice.isCarryingOutCommands = { [weak self] in self?.keepTalking?.isCarryingOutCommands ?? false }
        voice.onDiscarded = { [weak model] text in model?.delegate?.voiceEnded(unsent: text) }
    }

    /// Adds the menu bar item and registers the talk key. A second call does nothing.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        isShutDown = false
        let menuBar = MenuBarController(
            entries: { [weak self] in
                guard let self else { return [] }
                return MenuEntry.menu(
                    for: self.model, permissionsTitle: self.permissions?.title() ?? "Permissions",
                    updateTitle: self.updateEntry?.title(), timingTitle: self.timingTitle?(),
                    offersKeepTalking: self.keepTalking != nil)
            },
            perform: { [weak self] command in self?.perform(command) }
        )
        menuBar.install()
        self.menuBar = menuBar
        registerHoldKey()
        // The release event can be lost when the Mac sleeps or the user switches.
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.willSleepNotification, in: workspace) { $0.nobodyIsThere() }
        observe(NSWorkspace.sessionDidResignActiveNotification, in: workspace) { $0.nobodyIsThere() }
        // Nobody would see that the button left the microphone on.
        observe(NSWorkspace.screensDidSleepNotification, in: workspace) { $0.nobodyIsThere() }
        lockWatcher = LockWatcher { [weak self] in self?.nobodyIsThere() }
        observe(NSApplication.didChangeScreenParametersNotification, in: .default) { $0.windows.displaysChanged() }
    }

    private func observe(
        _ name: Notification.Name,
        in center: NotificationCenter,
        action: @escaping @MainActor @Sendable (InterfaceController) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            let owner = self
            MainActor.assumeIsolated {
                if let owner { action(owner) }
            }
        }
        observers.append((center, token))
    }

    func registerHoldKey() {
        let registered = hotKey.register(
            holdKey,
            onPress: { [weak self] in
                // The button turned the microphone on, so only the button turns it off.
                guard let self, !self.voice.isOn(from: .button) else { return }
                self.startTalking(from: .key)
            },
            onRelease: { [weak self] in
                guard let self, !self.voice.isOn(from: .button) else { return }
                self.onTalkKeyReleased?()
                self.voice.release()
            }
        )
        model.setHoldKeyNotice(
            registered ? nil : "\(holdKey.displayName) is in use by another app, so hold-to-talk is off."
        )
    }

    /// Refuses a question on screen, removes the menu bar item and talk key, and closes all windows. It does not
    /// stop a running task; the App does that itself.
    public func shutdown() {
        isShutDown = true
        isStarted = false
        heldAnnouncements = []
        model.refuseConfirmation()
        hotKey.unregister()
        voice.cancel()
        speaker.stopSpeaking()
        menuBar?.remove()
        menuBar = nil
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
        lockWatcher?.stop()
        lockWatcher = nil
        windows.hideMarker()
        windows.hideConfirmation()
        windows.hideCommandBar()
    }

    /// Opens the command bar, ready for typing unless Swoop is using the keyboard for a task or a question is
    /// on screen.
    public func openCommandBar() {
        guard !isShutDown else { return }
        isBarClosedForTask = false
        // The other app may have let go of the talk key by now.
        if model.holdKeyNotice != nil { registerHoldKey() }
        windows.showCommandBar(takingKeyboard: model.allowsKeyboard)
    }

    /// Sets saved preferences at launch, without calling the delegate.
    public func restore(modelChoice: ModelChoice, practiceMode: Bool, speaksReplies: Bool) {
        model.restore(modelChoice: modelChoice, practiceMode: practiceMode, speaksReplies: speaksReplies)
    }

    /// Throws away what the microphone button is recording, and turns the microphone off. The talk key is left alone.
    public func cancelButtonMicrophone() {
        voice.cancelButton()
    }

    private var isKeepTalkingOn: Bool { model.keepsTalking && keepTalking != nil }

    /// The Mac sleeps, is locked or has changed users. Spoken commands that are still waiting end with the recording.
    private func nobodyIsThere() {
        let hasCommands = model.commands?.isOpen == true
        cancelVoice()
        if hasCommands { model.stop() }
    }

    private func startTalking(from source: TalkSource) {
        guard !isShutDown, !isShowingConfirmation else { return }
        let keepsTalking = isKeepTalkingOn
        if keepsTalking {
            model.endPracticeModeIfDue()
            keepTalking?.talkAsked(from: source)
        }
        // Otherwise the microphone would hear Swoop.
        speaker.stopSpeaking()
        isTalkingOver = model.canStop
        if isTalkingOver {
            // The last words are dropped, so that they cannot resume the task while the key is down.
            // While keeping talking they are commands of their own, and the App holds everything until the key is up.
            if model.isFinishing, !voice.isKeepingTalk || !keepsTalking { voice.cancel() }
            isHoldingTask = true
            delegate?.talkOver()
            isHoldingTask = false
        }
        voice.press(from: source)
    }

    func send(spoken text: String) -> Bool {
        let isDealtWith = isTalkingOver ? model.submitOverTask(text) : model.submitSpoken(text)
        onSpokenHandled?()
        return isDealtWith
    }

    private func voiceChanged(_ activity: VoiceActivity) {
        if case .listening = activity { model.isKeepingTalk = voice.isKeepingTalk }
        model.apply(voice: activity)
        menuBar?.showMicrophone(on: model.isListening)
        switch activity {
        case .listening:
            if !isShutDown { windows.showCommandBar(takingKeyboard: false) }
        case .finishing:
            break
        case .off:
            // In one go, because a new announcement can cut off the one before.
            if !heldAnnouncements.isEmpty { windows.announce(heldAnnouncements.joined(separator: " ")) }
            heldAnnouncements = []
        }
    }

    /// The microphone is on, or about to go off.
    private var isMicrophoneBusy: Bool { model.isListening || model.isFinishing }

    /// Reads a result or notice out to VoiceOver users, but never into the open microphone.
    private func announce(_ text: String) {
        if isMicrophoneBusy {
            heldAnnouncements = Array((heldAnnouncements + [text]).suffix(3))
        } else {
            windows.announce(text)
        }
    }

    func perform(_ command: MenuCommand) {
        switch command {
        case .openCommandBar: openCommandBar()
        case .choose(let choice): model.setModelChoice(choice)
        case .practiceMode(let on): model.setPracticeMode(on)
        case .spokenReplies(let on): model.setSpeaksReplies(on)
        case .keepTalking(let on): model.setKeepsTalking(on)
        case .permissions: permissions?.open()
        case .update: updateEntry?.open()
        case .quit: NSApplication.shared.terminate(nil)
        }
    }

    /// The voice step in progress, so tests can wait for it.
    var voiceWork: Task<Void, Never>? { voice.work }

    // MARK: AssistantPresenting

    public func show(status: AssistantStatus) {
        guard !isShutDown else { return }
        let changed = status != model.status
        model.apply(status: status)
        switch status {
        case .idle, .paused, .finished, .failed:
            // No click is coming, so a marker left behind goes, and the command bar can come back.
            windows.hideMarker()
            isBarClosedForTask = false
        case .listening, .thinking, .acting, .awaitingConfirmation:
            break
        }
        guard changed, status != .idle else { return }
        if !windows.isCommandBarVisible, !isBarClosedForTask { windows.showCommandBar(takingKeyboard: false) }
        // Not the command bar's line, which shows the user's own words while listening.
        let text = StatusLine.make(status: status).text
        switch status {
        case .finished, .failed:
            announce(text)
            if model.speaksReplies, !isMicrophoneBusy { speaker.speak(text) }
        case .paused:
            if !isHoldingTask { announce(text) }
        case .idle, .listening, .thinking, .acting, .awaitingConfirmation:
            break
        }
    }

    public func showModel(_ tier: ModelTier) {
        model.apply(tier: tier)
    }

    public func showAvailableModels(_ tiers: [ModelTier]) {
        model.apply(availableTiers: tiers)
    }

    /// Call before the click, and `hideMarker()` after it.
    public func showMarker(at point: ScreenPoint, label: String) {
        guard !isShutDown else { return }
        windows.showMarker(at: point, label: label)
    }

    public func hideMarker() {
        windows.hideMarker()
    }

    public func showEarly(_ note: String) {
        guard !isShutDown else { return }
        model.notify(note)
    }
}

extension InterfaceController: ViewModelHost {
    func dismissCommandBar() {
        isBarClosedForTask = model.canStop
        windows.hideCommandBar()
    }

    func releaseKeyboard() {
        windows.releaseKeyboard()
    }

    func confirmationChanged(_ request: ConfirmationRequest?) {
        // The App holds input back before the card appears, and until it is gone.
        if let request {
            onConfirmationShowingChanged?(true)
            windows.showConfirmation(request)
        } else {
            windows.hideConfirmation()
            onConfirmationShowingChanged?(false)
        }
    }

    func cancelVoice() {
        voice.cancel()
    }

    func taskIsRunning() {
        // The user goes on talking while a command is carried out.
        if voice.isKeepingTalk, voice.state != .idle { return }
        voice.cancel()
    }

    func toggleMicrophone() {
        // While the key is held, letting go of it ends the recording.
        guard !voice.isOn(from: .key), !voice.isFinishingAsAsked else { return }
        if voice.isOn(from: .button) {
            onTalkKeyReleased?()
            if voice.isKeepingTalk, voice.state == .listening { keepTalking?.talkClickedOff() }
            voice.release(from: .button)
        } else {
            // The app in front must have the keyboard back before anything said is done.
            windows.releaseKeyboard()
            startTalking(from: .button)
        }
    }

    func spokenRepliesChanged(_ on: Bool) {
        if !on { speaker.stopSpeaking() }
        onSpokenRepliesChanged?(on)
    }

    func noticeShown(_ text: String) {
        guard !isShutDown else { return }
        windows.showCommandBar(takingKeyboard: false)
        announce(text)
    }
}

extension InterfaceController: TalkControlling {
    public func finishListening() {
        if voice.isKeepingTalk { voice.finishAsAsked() }
    }

    public func stopListening() {
        if voice.isKeepingTalk { voice.cancel() }
    }

    public func showCommands(_ view: KeepTalkingView?) {
        guard !isShutDown else { return }
        model.apply(commands: view)
    }

    public func keepForChecking(_ text: String, notice: String) {
        guard !isShutDown else { return }
        if !text.isEmpty { model.keepForChecking(text) }
        model.notify(notice)
    }
}
