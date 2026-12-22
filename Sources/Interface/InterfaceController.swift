import AppKit
import SwoopShared

/// Swoop's user interface. Create one, set `delegate`, then call `start()`.
///
/// Only a click or keyboard activation on the confirmation card approves an action; speech never
/// does. While a card is up, `isShowingConfirmation` is true, `onConfirmationShowingChanged` has
/// been called, and the talk key does nothing.
@MainActor
public final class InterfaceController: AssistantPresenting {
    public let model: AssistantViewModel
    public let holdKey: HoldKey

    /// Receives the user's commands. Held weakly.
    public var delegate: AssistantControlling? {
        get { model.delegate }
        set { model.delegate = newValue }
    }

    /// Called when a confirmation card appears or goes away.
    public var onConfirmationShowingChanged: ((Bool) -> Void)?
    public var isShowingConfirmation: Bool { model.pendingConfirmation != nil }

    private let windows: InterfaceWindows
    private let speaker: SpeechSpeaking
    private let hotKey: HotKeyRegistering
    private let voice: VoiceSession
    private let permissions: PermissionsMenuEntry?
    private var menuBar: MenuBarController?
    private var observers: [NSObjectProtocol] = []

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
        voice.onListening = { [weak self] listening, heard in
            guard let self else { return }
            self.model.apply(listening: listening, heard: heard)
            if listening { self.windows.showCommandBar(takingKeyboard: false) }
        }
        voice.onTranscript = { [weak model] text in model?.submitSpoken(text) }
        voice.onNotice = { [weak self] text in
            guard let self else { return }
            self.model.showNotice(text)
            self.windows.showCommandBar(takingKeyboard: false)
            self.windows.announce(text)
        }
    }

    /// Adds the menu bar item and registers the talk key.
    public func start() {
        let menuBar = MenuBarController(
            entries: { [weak self] in
                guard let self else { return [] }
                return MenuEntry.menu(for: self.model, permissionsTitle: self.permissions?.title() ?? "Permissions")
            },
            perform: { [weak self] command in self?.perform(command) }
        )
        menuBar.install()
        self.menuBar = menuBar
        registerHoldKey()
        // The release event can be lost when the Mac sleeps or the user switches.
        let center = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let owner = self
                MainActor.assumeIsolated { owner?.cancelVoice() }
            }
        }
    }

    func registerHoldKey() {
        let registered = hotKey.register(
            holdKey,
            onPress: { [weak self] in self?.holdKeyPressed() },
            onRelease: { [weak self] in self?.voice.release() }
        )
        if !registered {
            model.showNotice("\(holdKey.displayName) is in use by another app, so hold-to-talk is off.")
        }
    }

    /// Removes the menu bar item and talk key and closes all windows.
    public func shutdown() {
        hotKey.unregister()
        voice.cancel()
        speaker.stopSpeaking()
        menuBar?.remove()
        menuBar = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers = []
        windows.hideMarker()
        windows.hideConfirmation()
        windows.hideCommandBar()
    }

    /// Opens the command bar ready for typing.
    public func openCommandBar() {
        windows.showCommandBar(takingKeyboard: true)
    }

    /// Sets saved preferences at launch, without calling the delegate.
    public func restore(modelChoice: ModelChoice, practiceMode: Bool, speaksReplies: Bool) {
        model.restore(modelChoice: modelChoice, practiceMode: practiceMode, speaksReplies: speaksReplies)
    }

    private func holdKeyPressed() {
        guard !isShowingConfirmation else { return }
        // Otherwise the microphone would hear Swoop.
        speaker.stopSpeaking()
        guard model.canSubmit else {
            model.showNotice("A task is running. Stop it before giving a new command.")
            return
        }
        voice.press()
    }

    func perform(_ command: MenuCommand) {
        switch command {
        case .openCommandBar: openCommandBar()
        case .choose(let choice): model.setModelChoice(choice)
        case .practiceMode(let on): model.setPracticeMode(on)
        case .spokenReplies(let on): model.setSpeaksReplies(on)
        case .permissions: permissions?.open()
        case .quit: NSApplication.shared.terminate(nil)
        }
    }

    /// The voice step in progress, so tests can wait for it.
    var voiceWork: Task<Void, Never>? { voice.work }

    // MARK: AssistantPresenting

    public func show(status: AssistantStatus) {
        let changed = status != model.status
        model.apply(status: status)
        guard changed, status != .idle else { return }
        if !windows.isCommandBarVisible { windows.showCommandBar(takingKeyboard: false) }
        switch status {
        case .finished, .failed:
            let text = model.statusLine.text
            windows.announce(text)
            if model.speaksReplies { speaker.speak(text) }
        case .paused:
            windows.announce(model.statusLine.text)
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

    public func showMarker(at point: ScreenPoint, label: String) {
        windows.showMarker(at: point, label: label)
    }

    public func hideMarker() {
        windows.hideMarker()
    }
}

extension InterfaceController: ViewModelHost {
    func dismissCommandBar() {
        windows.hideCommandBar()
    }

    func releaseKeyboard() {
        windows.releaseKeyboard()
    }

    func confirmationChanged(_ request: ConfirmationRequest?) {
        if let request {
            windows.showConfirmation(request)
        } else {
            windows.hideConfirmation()
        }
        onConfirmationShowingChanged?(request != nil)
    }

    func cancelVoice() {
        voice.cancel()
    }

    func spokenRepliesChanged(_ on: Bool) {
        if !on { speaker.stopSpeaking() }
    }
}
