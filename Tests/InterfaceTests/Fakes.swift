import Foundation
import SwoopShared
@testable import SwoopInterface

@MainActor
final class FakeController: AssistantControlling {
    var calls: [String] = []
    var confirmations: [(UUID, Bool)] = []
    /// Runs at the start of `confirm`, to see what has happened by then.
    var onConfirm: () -> Void = {}

    func submit(_ text: String) { calls.append("submit \(text)") }
    func confirm(_ id: UUID, approved: Bool) {
        onConfirm()
        confirmations.append((id, approved))
        calls.append("confirm \(approved)")
    }
    func stop() { calls.append("stop") }
    func resume() { calls.append("resume") }
    func talkOver() { calls.append("talkOver") }
    func setModelChoice(_ choice: ModelChoice) { calls.append("model \(choice.tag)") }
    func setPracticeMode(_ on: Bool) { calls.append("practice \(on)") }
}

@MainActor
final class FakeWindows: InterfaceWindows {
    var calls: [String] = []
    var isCommandBarVisible = false
    var confirmation: ConfirmationRequest?
    var announced: [String] = []
    var marker: ScreenPoint?
    var onCardChange: () -> Void = {}

    func showCommandBar(takingKeyboard: Bool) {
        isCommandBarVisible = true
        calls.append(takingKeyboard ? "bar+keyboard" : "bar")
    }
    func hideCommandBar() {
        isCommandBarVisible = false
        calls.append("hideBar")
    }
    func releaseKeyboard() { calls.append("release") }
    func showConfirmation(_ request: ConfirmationRequest) {
        confirmation = request
        onCardChange()
    }
    func hideConfirmation() {
        confirmation = nil
        onCardChange()
    }
    func showMarker(at point: ScreenPoint, label: String) { marker = point }
    func hideMarker() { marker = nil }
    func displaysChanged() { calls.append("displays") }
    func announce(_ text: String) { announced.append(text) }
}

/// Answers at once, or when the test says so if `pausesPermission` or `pausesFinish` is set.
@MainActor
final class FakeSpeech: SpeechRecognizing {
    var isOnDeviceSupported = true
    var granted = true
    var denial = VoicePermission.microphoneDenied
    var failsToStart = false
    var startError = SpeechError.noMicrophone
    var transcript = "open the example app"
    var isFinal = true
    var pausesPermission = false
    var pausesFinish = false
    var pausesSteady = false
    var failsToSettle = false
    var permissionRequests = 0
    var starts = 0
    var cancels = 0
    var isRecording = false
    private(set) var event: (@MainActor @Sendable (SpeechEvent) -> Void)?
    private var permissionWaiter: CheckedContinuation<Void, Never>?
    private var finishWaiter: CheckedContinuation<Void, Never>?
    private var steadyWaiter: CheckedContinuation<Void, Never>?

    var isAskingPermission: Bool { permissionWaiter != nil }
    var isFinishing: Bool { finishWaiter != nil }
    var isSettling: Bool { steadyWaiter != nil }

    func requestPermission() async -> VoicePermission {
        permissionRequests += 1
        if pausesPermission { await withCheckedContinuation { permissionWaiter = $0 } }
        return granted ? .granted : denial
    }
    func start(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws {
        if failsToStart { throw startError }
        starts += 1
        isRecording = true
        event = onEvent
    }
    func waitUntilSteady() async throws {
        if pausesSteady { await withCheckedContinuation { steadyWaiter = $0 } }
        if failsToSettle { throw SpeechError.noMicrophone }
    }
    func becomeSteady() {
        steadyWaiter?.resume()
        steadyWaiter = nil
    }
    /// Whether the last finish would have been hurried for the words it gave.
    private(set) var wasHurried = false

    func finish(hurryIf: @escaping @MainActor @Sendable (String) -> Bool) async -> SpokenText {
        wasHurried = hurryIf(transcript)
        isRecording = false
        let result = SpokenText(text: transcript, isFinal: isFinal)
        if pausesFinish { await withCheckedContinuation { finishWaiter = $0 } }
        return result
    }
    func cancel() {
        cancels += 1
        isRecording = false
    }

    func partial(_ text: String) { event?(.partial(text)) }
    func answerPermission() {
        permissionWaiter?.resume()
        permissionWaiter = nil
    }
    func completeFinish() {
        finishWaiter?.resume()
        finishWaiter = nil
    }
}

@MainActor
final class FakeSpeaker: SpeechSpeaking {
    var spoken: [String] = []
    var stops = 0
    func speak(_ text: String) { spoken.append(text) }
    func stopSpeaking() { stops += 1 }
}

@MainActor
final class FakeHotKey: HotKeyRegistering {
    var succeeds = true
    var press: () -> Void = {}
    var release: () -> Void = {}
    var isRegistered = false

    func register(_ key: HoldKey, onPress: @escaping () -> Void, onRelease: @escaping () -> Void) -> Bool {
        press = onPress
        release = onRelease
        isRegistered = succeeds
        return succeeds
    }
    func unregister() { isRegistered = false }
}

/// A controller wired to fakes.
@MainActor
struct Rig {
    let delegate = FakeController()
    let windows = FakeWindows()
    let speech = FakeSpeech()
    let speaker = FakeSpeaker()
    let hotKey = FakeHotKey()
    let ui: InterfaceController

    var model: AssistantViewModel { ui.model }

    init() {
        ui = InterfaceController(
            model: AssistantViewModel(),
            windows: windows,
            speech: speech,
            speaker: speaker,
            hotKey: hotKey
        )
        ui.delegate = delegate
        ui.registerHoldKey()
    }

    /// Presses the talk key and waits for the microphone to start.
    func hold() async {
        hotKey.press()
        await ui.voiceWork?.value
    }

    /// Releases the talk key and waits for the text.
    func letGo() async {
        hotKey.release()
        await ui.voiceWork?.value
    }
}

/// Lets waiting work on the main actor run until `condition` holds, for at most five seconds.
@MainActor
func until(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

func exampleRequest() -> ConfirmationRequest {
    ConfirmationRequest(title: "Send this message?", detail: "An example message.", confirmLabel: "Send")
}
