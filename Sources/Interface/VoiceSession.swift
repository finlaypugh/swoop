import Foundation

/// Turns microphone audio into text, on this Mac only.
@MainActor
protocol SpeechRecognizing: AnyObject {
    /// False when the current language cannot be recognised on device. Never prompts.
    var isOnDeviceSupported: Bool { get }
    /// Asks for microphone and speech permission, prompting only the first time.
    func requestPermission() async -> Bool
    func start(onPartial: @escaping @MainActor (String) -> Void) throws
    /// Stops the microphone at once, then returns the final text.
    func finish() async -> String
    /// Stops the microphone and throws the audio away.
    func cancel()
}

/// The hold-to-talk state machine. The microphone is on only in `.listening`, which is only
/// entered while the key is held.
@MainActor
final class VoiceSession {
    enum State: Equatable {
        case idle
        case starting
        case listening
        case finishing
    }

    static let unsupportedNotice =
        "Voice needs on-device speech recognition, which is not available for your language. Please type instead."
    static let deniedNotice =
        "Swoop needs Microphone and Speech Recognition access. Turn them on in System Settings, Privacy & Security."
    static let failedNotice = "The microphone could not start."
    static let tooLongNotice = "Recording stopped after a minute. Hold the key again to talk."

    private(set) var state: State = .idle
    private var isHeld = false
    /// Changes when a session is cancelled, so late results are ignored.
    private var generation = 0
    /// The latest asynchronous step, so tests can wait for it.
    private(set) var work: Task<Void, Never>?
    private var limit: Task<Void, Never>?

    private let speech: SpeechRecognizing
    private let waitForLimit: @Sendable () async throws -> Void

    var onListening: (Bool, String) -> Void = { _, _ in }
    var onTranscript: (String) -> Void = { _ in }
    var onNotice: (String) -> Void = { _ in }

    init(
        speech: SpeechRecognizing,
        waitForLimit: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(60)) }
    ) {
        self.speech = speech
        self.waitForLimit = waitForLimit
    }

    func press() {
        isHeld = true
        guard state == .idle else { return }
        guard speech.isOnDeviceSupported else {
            onNotice(Self.unsupportedNotice)
            return
        }
        state = .starting
        let current = generation
        work = Task {
            let granted = await speech.requestPermission()
            guard current == generation, state == .starting else { return }
            guard granted else {
                state = .idle
                onNotice(Self.deniedNotice)
                return
            }
            // The key may have been let go while a permission prompt was up.
            guard isHeld else {
                state = .idle
                return
            }
            begin(current)
        }
    }

    func release() {
        isHeld = false
        switch state {
        case .idle, .finishing:
            break
        case .starting:
            cancel()
        case .listening:
            state = .finishing
            limit?.cancel()
            let current = generation
            work = Task {
                let text = await speech.finish()
                guard current == generation else { return }
                state = .idle
                onListening(false, "")
                if !text.isEmpty { onTranscript(text) }
            }
        }
    }

    func cancel() {
        guard state != .idle else { return }
        generation += 1
        state = .idle
        limit?.cancel()
        speech.cancel()
        onListening(false, "")
    }

    private func begin(_ current: Int) {
        do {
            try speech.start { [weak self] partial in
                guard let self, current == self.generation, self.state == .listening else { return }
                self.onListening(true, partial)
            }
        } catch {
            state = .idle
            onNotice(Self.failedNotice)
            return
        }
        state = .listening
        onListening(true, "")
        // In case the release event is lost, the microphone does not stay on.
        limit = Task { [weak self, waitForLimit] in
            do { try await waitForLimit() } catch { return }
            guard let self, current == self.generation, self.state == .listening else { return }
            self.cancel()
            self.onNotice(Self.tooLongNotice)
        }
    }
}
