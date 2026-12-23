import Foundation

/// What the user said. Only a final text is known to be complete.
struct SpokenText: Equatable, Sendable {
    var text: String
    var isFinal: Bool
}

enum VoicePermission: Sendable {
    case granted, microphoneDenied, speechDenied
}

/// Errors from starting a recording. Any other error also means that the microphone did not start.
enum SpeechError: Error {
    case noMicrophone
    case recognitionUnavailable
}

/// What happens during a recording.
enum SpeechEvent: Equatable, Sendable {
    /// All the words so far.
    case partial(String)
    /// Recognition ended by itself, with or without an error. Later words are not heard.
    case ended
    /// The audio device changed, so the microphone stopped.
    case deviceChanged
}

/// Turns microphone audio into text, on this Mac only.
@MainActor
protocol SpeechRecognizing: AnyObject {
    /// False when the current language cannot be recognised on device. Never prompts.
    var isOnDeviceSupported: Bool { get }
    /// Asks for microphone and speech permission, prompting only the first time.
    func requestPermission() async -> VoicePermission
    /// `onEvent` is called in the order things happened.
    func start(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws
    /// The text of this recording so far. Final when recognition ended by itself without losing anything.
    var soFar: SpokenText { get }
    /// Stops the microphone at once, then returns the text.
    func finish() async -> SpokenText
    /// Stops the microphone and throws the audio away.
    func cancel()
}

/// What the user should see of the voice session.
enum VoiceActivity: Equatable, Sendable {
    case off
    /// The microphone is on.
    case listening(heard: String)
    /// The microphone is off and the last words are being worked out.
    case finishing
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

    /// Why a recording ended.
    private enum Ending {
        case released, timeLimit, recognitionStopped, deviceChanged

        @MainActor func notice(hasText: Bool) -> String {
            switch self {
            case .released: return hasText ? unfinishedNotice : nothingHeardNotice
            case .timeLimit: return tooLongNotice
            case .recognitionStopped: return stoppedNotice
            case .deviceChanged: return deviceNotice
            }
        }
    }

    static let unsupportedNotice = "Voice needs speech recognition on this Mac, and it is not ready for your language. "
        + "The language may need to be added to Dictation in System Settings, Keyboard. Please type instead for now."
    static let deniedNotice =
        "Swoop needs Microphone access. Turn it on in System Settings, Privacy & Security, Microphone."
    static let speechDeniedNotice =
        "Swoop needs Speech Recognition access. Turn it on in System Settings, Privacy & Security, Speech Recognition."
    static let failedNotice = "The microphone could not start."
    static let unavailableNotice = "Speech recognition is not available right now. Try again soon, or type instead."
    static let tooLongNotice = "Recording stopped after a minute, and nothing was sent."
    static let stoppedNotice = "Speech recognition stopped before you let go of the key, so nothing was sent."
    static let deviceNotice = "The microphone changed, so recording stopped and nothing was sent."
    static let unfinishedNotice =
        "Swoop may have missed the end of that, so nothing was sent. Check the text, then choose Go."
    static let nothingHeardNotice = "Swoop did not hear anything. Hold the key while you talk."
    static let alreadySentNotice = "Swoop is working on what you just said. Stop it before giving a new command."

    /// Most times recognition is started again while the key stays down, so that a broken one cannot go round for ever.
    static let maxRestarts = 10

    private(set) var state: State = .idle
    /// Words from recognitions that ended by themselves while the key was held, and whether none may be missing.
    private var carried = ""
    private var isCarriedComplete = true
    /// Counts the recognitions of one recording, so that an ended one is not heard from again.
    private var segment = 0
    private var restarts = 0
    /// The key went down again and has not come up since.
    private var isHeld = false
    /// Changes when a session is cancelled, so late results are ignored.
    private var generation = 0
    /// The latest asynchronous step, so tests can wait for it.
    private(set) var work: Task<Void, Never>?
    private var limit: Task<Void, Never>?

    private let speech: SpeechRecognizing
    private let waitForLimit: @Sendable () async throws -> Void

    var onActivity: (VoiceActivity) -> Void = { _ in }
    /// Receives a complete command. Returns true if it was sent.
    var onTranscript: (String) -> Bool = { _ in false }
    /// Receives text that may be incomplete, for the user to check. It must not be sent.
    var onUnfinishedText: (String) -> Void = { _ in }
    var onNotice: (String) -> Void = { _ in }
    /// The microphone came on.
    var onBegan: () -> Void = {}
    /// The words so far, which may still change.
    var onHeard: (String) -> Void = { _ in }
    /// The recording is over and nothing was sent. Holds the text left for the user to check, if any.
    var onDiscarded: (String?) -> Void = { _ in }

    init(
        speech: SpeechRecognizing,
        waitForLimit: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(60)) }
    ) {
        self.speech = speech
        self.waitForLimit = waitForLimit
    }

    /// While the last recording is still finishing, a new one starts afterwards if the key is still held.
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
            let permission = await speech.requestPermission()
            // Letting go of the key while a prompt was up has already cancelled this.
            guard current == generation else { return }
            switch permission {
            case .granted: begin(current)
            case .microphoneDenied: fail(Self.deniedNotice)
            case .speechDenied: fail(Self.speechDeniedNotice)
            }
        }
    }

    func release() {
        isHeld = false
        switch state {
        case .idle, .finishing: break
        case .starting: cancel()
        case .listening: end(.released)
        }
    }

    func cancel() {
        isHeld = false
        guard state != .idle else { return }
        generation += 1
        state = .idle
        limit?.cancel()
        speech.cancel()
        onDiscarded(nil)
        onActivity(.off)
    }

    private func fail(_ notice: String) {
        state = .idle
        onNotice(notice)
    }

    private func begin(_ current: Int) {
        (carried, isCarriedComplete, restarts) = ("", true, 0)
        do {
            try listen(current)
        } catch SpeechError.recognitionUnavailable {
            fail(Self.unavailableNotice)
            return
        } catch {
            fail(Self.failedNotice)
            return
        }
        state = .listening
        onActivity(.listening(heard: ""))
        onBegan()
        // In case the release event is lost, the microphone does not stay on.
        limit = Task { [weak self, waitForLimit] in
            do { try await waitForLimit() } catch { return }
            guard let self, current == self.generation, self.state == .listening else { return }
            self.end(.timeLimit)
        }
    }

    private func listen(_ current: Int) throws {
        segment += 1
        let part = segment
        try speech.start { [weak self] event in
            guard let self, current == self.generation, part == self.segment, self.state == .listening else { return }
            switch event {
            case .partial(let text):
                let words = self.joined(text)
                self.onActivity(.listening(heard: words))
                self.onHeard(words)
            case .ended:
                if self.isHeld, self.restarts < Self.maxRestarts {
                    self.restart(current)
                } else {
                    self.end(.recognitionStopped)
                }
            case .deviceChanged: self.end(.deviceChanged)
            }
        }
    }

    /// Keeps what was heard and listens again, because the key is still down.
    private func restart(_ current: Int) {
        restarts += 1
        let spoken = speech.soFar
        let words = spoken.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            carried = joined(words)
            if !spoken.isFinal { isCarriedComplete = false }
        }
        do {
            try listen(current)
        } catch {
            // What was heard is already kept, and the failed start has thrown the old text away.
            end(.recognitionStopped)
        }
    }

    /// The new words after the ones carried over.
    private func joined(_ text: String) -> String {
        [carried, text].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The whole recording. A last part with no words in it takes nothing from what was carried over.
    private func whole(_ last: SpokenText) -> SpokenText {
        guard !carried.isEmpty else { return last }
        let words = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return SpokenText(text: joined(words), isFinal: isCarriedComplete && (words.isEmpty || last.isFinal))
    }

    private func end(_ ending: Ending) {
        // Only a new press may start another recording.
        isHeld = false
        state = .finishing
        limit?.cancel()
        // Each recording has its own number, so nothing left over from this one reaches the next.
        generation += 1
        let current = generation
        onActivity(.finishing)
        work = Task {
            let last = await speech.finish()
            guard current == generation else { return }
            let spoken = whole(last)
            state = .idle
            onActivity(.off)
            // Read first, because sending a command cancels voice, which forgets the key.
            let isHeldAgain = isHeld
            if deliver(spoken, ending) {
                if isHeldAgain { onNotice(Self.alreadySentNotice) }
            } else {
                let text = spoken.text.trimmingCharacters(in: .whitespacesAndNewlines)
                onDiscarded(text.isEmpty ? nil : text)
                if isHeld, state == .idle { press() }
            }
        }
    }

    /// Sends the text only if it is complete and the user ended the recording. True if it was sent.
    private func deliver(_ spoken: SpokenText, _ ending: Ending) -> Bool {
        let text = spoken.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ending == .released, spoken.isFinal, !text.isEmpty { return onTranscript(text) }
        if !text.isEmpty { onUnfinishedText(text) }
        onNotice(ending.notice(hasText: !text.isEmpty))
        return false
    }
}
