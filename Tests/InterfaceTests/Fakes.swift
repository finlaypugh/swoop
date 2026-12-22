import Foundation
import SwoopShared
@testable import SwoopInterface

@MainActor
final class FakeController: AssistantControlling {
    var calls: [String] = []
    var confirmations: [(UUID, Bool)] = []

    func submit(_ text: String) { calls.append("submit \(text)") }
    func confirm(_ id: UUID, approved: Bool) {
        confirmations.append((id, approved))
        calls.append("confirm \(approved)")
    }
    func stop() { calls.append("stop") }
    func resume() { calls.append("resume") }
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

    func showCommandBar(takingKeyboard: Bool) {
        isCommandBarVisible = true
        calls.append(takingKeyboard ? "bar+keyboard" : "bar")
    }
    func hideCommandBar() {
        isCommandBarVisible = false
        calls.append("hideBar")
    }
    func releaseKeyboard() { calls.append("release") }
    func showConfirmation(_ request: ConfirmationRequest) { confirmation = request }
    func hideConfirmation() { confirmation = nil }
    func showMarker(at point: ScreenPoint, label: String) { marker = point }
    func hideMarker() { marker = nil }
    func announce(_ text: String) { announced.append(text) }
}

@MainActor
final class FakeSpeech: SpeechRecognizing {
    var isOnDeviceSupported = true
    var granted = true
    var failsToStart = false
    var transcript = "open the example app"
    var permissionRequests = 0
    var starts = 0
    var cancels = 0
    var isRecording = false
    var partial: (@MainActor (String) -> Void)?

    func requestPermission() async -> Bool {
        permissionRequests += 1
        return granted
    }
    func start(onPartial: @escaping @MainActor (String) -> Void) throws {
        if failsToStart { throw SpeechError.unavailable }
        starts += 1
        isRecording = true
        partial = onPartial
    }
    func finish() async -> String {
        isRecording = false
        return transcript
    }
    func cancel() {
        cancels += 1
        isRecording = false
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

func exampleRequest() -> ConfirmationRequest {
    ConfirmationRequest(title: "Send this message?", detail: "An example message.", confirmLabel: "Send")
}
