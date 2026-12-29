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
    /// Only in a long recording: Speech's text as it is, and the other things the App must know to read it.
    case long(HeardSpeech)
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
    /// For a recording of several minutes. Its words come as `.long`, and `finish` then returns only Speech's last text.
    func startLong(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws
    /// Returns once the microphone runs undisturbed, so that nothing said from then on is lost. Call it after `start`.
    /// Throws when the microphone does not come to that.
    func waitUntilSteady() async throws
    /// Stops the microphone at once, then returns the text. It may stop waiting for the final text early when `hurryIf`
    /// is true of the words heard so far.
    func finish(hurryIf: @escaping @MainActor @Sendable (String) -> Bool) async -> SpokenText
    /// Why the last text did not count as final, in a few words for the user. Holds none of what was said.
    var doubt: String? { get }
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

extension SpeechRecognizing {
    var doubt: String? { nil }
    func waitUntilSteady() async throws {}
    func startLong(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws { try start(onEvent: onEvent) }
}

/// The state machine behind the talk key and the microphone button. The microphone is on only in `.listening`, and for a
/// moment before it in `.starting`. Both are only entered while the key is held or the button is on.
///
/// No release will come for the button, so its recording also ends after a time without words, and when the user says
/// so. Only a click, letting go of the key, or being asked to stop listening sends what was said.
///
/// A recording that keeps talking hands everything on as it is heard, and reads nothing itself.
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
        case released, askedOff, quiet, timeLimit, recognitionStopped, deviceChanged

        @MainActor func notice(hasText: Bool, from source: TalkSource) -> String {
            switch self {
            case .released, .askedOff:
                if hasText { return unfinishedNotice }
                return source == .key ? nothingHeardNotice : nothingHeardByButtonNotice
            case .quiet: return quietNotice
            case .timeLimit: return tooLongNotice
            case .recognitionStopped: return source == .key ? stoppedNotice : stoppedByButtonNotice
            case .deviceChanged: return deviceNotice
            }
        }

        /// For a recording that took commands as they were said: what is left was not sent.
        @MainActor func longNotice() -> String {
            switch self {
            case .released, .askedOff: return longUnfinishedNotice
            case .quiet: return longQuietNotice
            case .timeLimit: return longLimitNotice
            case .recognitionStopped: return longStoppedNotice
            case .deviceChanged: return longDeviceNotice
            }
        }
    }

    /// What became of the words.
    private enum Delivery {
        case sent
        /// Holds the text left for the user to check, if any.
        case notSent(String?)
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
    static let nothingHeardByButtonNotice = "Swoop did not hear anything. Click the microphone, then talk."
    static let stoppedByButtonNotice = "Speech recognition stopped by itself, so nothing was sent."
    static let quietNotice = "The microphone went off because you stopped talking, and nothing was sent."
    private static let rest = "What was left is in the text field. Check it, then choose Go."
    static let longUnfinishedNotice = "Swoop may have missed the end of that. \(rest)"
    static let longQuietNotice = "The microphone went off because you stopped talking. \(rest)"
    static let longLimitNotice = "The microphone went off because it was on for long. \(rest)"
    static let longStoppedNotice = "Speech recognition stopped by itself. \(rest)"
    static let longDeviceNotice = "The microphone changed and went off. \(rest)"
    static let alreadySentNotice = "Swoop is working on what you just said. Stop it before giving a new command."

    /// Longer than this without a new word counts as a pause.
    static let pause = Duration.seconds(1)

    private(set) var state: State = .idle
    /// What turned the present or last recording on.
    private(set) var source: TalkSource = .key
    /// The present recording takes one command after another.
    private(set) var isKeepingTalk = false
    /// Words were heard in the present recording.
    private var hasHeardWords = false
    /// Asked for while the last recording was finishing: the key went down again and has not come up since, or the
    /// button was clicked.
    private var next: TalkSource?
    /// Why the last recording ended.
    private var lastEnding: Ending?
    /// Changes when a session is cancelled, so late results are ignored.
    private var generation = 0
    /// The latest asynchronous step, so tests can wait for it.
    private(set) var work: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var quiet: Task<Void, Never>?
    /// "Stop listening" was heard, and more words may still change that.
    private var asked: Task<Void, Never>?
    /// The words so far, when they last changed, and what they were at the last pause.
    private var words = ""
    private var changedAt: ContinuousClock.Instant
    private var settled = ""

    private let speech: SpeechRecognizing
    private let waitForLimit: @Sendable () async throws -> Void
    private let waitForQuiet: @Sendable () async throws -> Void
    private let waitForMore: @Sendable () async throws -> Void
    private let waitForLongLimit: @Sendable (TalkSource) async throws -> Void
    private let now: () -> ContinuousClock.Instant

    /// Whether the next recording takes one command after another.
    var keepsTalking: () -> Bool = { false }
    /// While keeping talking: the microphone came on, something was heard, and it is over.
    var onTalkBegan: (TalkSource) -> Void = { _ in }
    var onTalkHeard: (HeardSpeech) -> Void = { _ in }
    var onTalkEnded: (TalkEnd) -> Void = { _ in }
    /// Whether silence means nothing, because a command is being carried out.
    var isCarryingOutCommands: () -> Bool = { false }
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
    /// True when text that may be incomplete is harmless to send.
    var mayRunUnfinished: (String) -> Bool = { _ in false }

    init(
        speech: SpeechRecognizing,
        waitForLimit: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(60)) },
        waitForQuiet: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(30)) },
        waitForMore: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) },
        waitForLongLimit: @escaping @Sendable (TalkSource) async throws -> Void = {
            try await Task.sleep(for: .seconds($0 == .button ? 300 : 180))
        },
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.speech = speech
        self.waitForLimit = waitForLimit
        self.waitForQuiet = waitForQuiet
        self.waitForMore = waitForMore
        self.waitForLongLimit = waitForLongLimit
        self.now = now
        changedAt = now()
    }

    /// Whether the microphone is on because of this, or is about to come on.
    func isOn(from source: TalkSource) -> Bool {
        next == source || (self.source == source && (state == .starting || state == .listening))
    }

    /// The user said "stop listening", and the last words are being worked out. A click now was meant to do the same.
    var isFinishingAsAsked: Bool { state == .finishing && lastEnding == .askedOff }

    /// While the last recording is still finishing, a new one starts afterwards if it is still wanted then.
    func press(from source: TalkSource = .key) {
        guard state == .idle else {
            if state == .finishing { next = source }
            return
        }
        guard speech.isOnDeviceSupported else {
            onNotice(Self.unsupportedNotice)
            return
        }
        self.source = source
        isKeepingTalk = keepsTalking()
        state = .starting
        let current = generation
        work = Task {
            let permission = await speech.requestPermission()
            // Letting go of the key while a prompt was up has already cancelled this.
            guard current == generation else { return }
            switch permission {
            case .granted: await begin(current)
            case .microphoneDenied: fail(Self.deniedNotice)
            case .speechDenied: fail(Self.speechDeniedNotice)
            }
        }
    }

    /// Ends only a recording that the same thing started.
    func release(from source: TalkSource = .key) {
        if next == source { next = nil }
        guard self.source == source else { return }
        switch state {
        case .idle, .finishing: break
        case .starting: cancel()
        case .listening: end(.released)
        }
    }

    /// Throws the button's recording away. One with the talk key goes on.
    func cancelButton() {
        if next == .button { next = nil }
        if source == .button { cancel() }
    }

    func cancel() {
        next = nil
        guard state != .idle else { return }
        let wasOn = state != .starting
        generation += 1
        state = .idle
        stopTimers()
        speech.cancel()
        if !isKeepingTalk {
            onDiscarded(nil)
        } else if wasOn {
            onTalkEnded(.cancelled)
        }
        onActivity(.off)
    }

    private func stopTimers() {
        limit?.cancel()
        quiet?.cancel()
        asked?.cancel()
    }

    private func fail(_ notice: String) {
        state = .idle
        onNotice(notice)
    }

    private func begin(_ current: Int) async {
        do {
            let onEvent: @MainActor @Sendable (SpeechEvent) -> Void = { [weak self] event in
                guard let self, current == self.generation, self.state == .listening else { return }
                switch event {
                case .partial(let text):
                    if self.isKeepingTalk { self.hear(.words(text, .partial)) } else { self.hear(text) }
                case .long(let speech): if self.isKeepingTalk { self.hear(speech) }
                case .ended: self.end(.recognitionStopped)
                case .deviceChanged: self.end(.deviceChanged)
                }
            }
            if isKeepingTalk {
                try speech.startLong(onEvent: onEvent)
            } else {
                try speech.start(onEvent: onEvent)
            }
            try await speech.waitUntilSteady()
        } catch {
            guard current == generation else { return }
            speech.cancel()
            if case SpeechError.recognitionUnavailable = error {
                fail(Self.unavailableNotice)
            } else {
                fail(Self.failedNotice)
            }
            return
        }
        // Letting go of the key or a second click meanwhile has already cancelled this.
        guard current == generation else { return }
        state = .listening
        (words, settled, changedAt) = ("", "", now())
        hasHeardWords = false
        onActivity(.listening(heard: ""))
        if isKeepingTalk { onTalkBegan(source) } else { onBegan() }
        // The App may have found a reason not to listen.
        guard current == generation, state == .listening else { return }
        // In case the release event is lost, the microphone does not stay on.
        limit = Task { [weak self, waitForLimit, waitForLongLimit, isKeepingTalk, source] in
            do {
                if isKeepingTalk { try await waitForLongLimit(source) } else { try await waitForLimit() }
            } catch { return }
            guard let self, current == self.generation, self.state == .listening else { return }
            self.end(.timeLimit)
        }
        waitForSilence()
    }

    private func hear(_ text: String) {
        onActivity(.listening(heard: text))
        guard source == .button else {
            onHeard(text)
            return
        }
        let isNew = text != words
        if isNew {
            let time = now()
            if time - changedAt >= Self.pause { settled = words }
            (words, changedAt) = (text, time)
            waitForSilence()
        }
        let reading = StopListening.read(text, settled: settled)
        switch reading {
        case .no, .unsure: onHeard(text)
        case .yes(let rest): if !rest.isEmpty { onHeard(rest) }
        }
        guard isNew else { return }
        asked?.cancel()
        guard reading != .no else { return }
        asked = after(waitForMore, .askedOff)
    }

    /// Everything goes on to the App, which also reads "stop listening".
    private func hear(_ speech: HeardSpeech) {
        if case .words(let text, _) = speech, text != words {
            words = text
            if !text.isEmpty { hasHeardWords = true }
            waitForSilence()
        }
        onTalkHeard(speech)
    }

    /// The user is done talking, and everything they said counts.
    func finishAsAsked() {
        if state == .listening { end(.askedOff) }
    }

    /// Starts the time without words afresh. The talk key needs no such limit: somebody is holding it.
    private func waitForSilence() {
        guard source == .button else { return }
        quiet?.cancel()
        quiet = after(waitForQuiet, .quiet)
    }

    /// Ends this recording after a wait, unless the wait is cancelled first.
    private func after(_ wait: @escaping @Sendable () async throws -> Void, _ ending: Ending) -> Task<Void, Never> {
        let current = generation
        return Task { [weak self] in
            do { try await wait() } catch { return }
            guard !Task.isCancelled, let self, current == self.generation, self.state == .listening else { return }
            if ending == .quiet, self.isKeepingTalk, self.isCarryingOutCommands() {
                self.waitForSilence()
                return
            }
            self.end(ending)
        }
    }

    private func end(_ ending: Ending) {
        // Only a new press may start another recording.
        next = nil
        lastEnding = ending
        state = .finishing
        stopTimers()
        // Each recording has its own number, so nothing left over from this one reaches the next.
        generation += 1
        let current = generation
        onActivity(.finishing)
        let mayHurry = ending == .released && !isKeepingTalk
        work = Task {
            let spoken = await speech.finish { [weak self] words in
                guard mayHurry, let self, current == self.generation else { return false }
                return self.mayRunUnfinished(words) && !Self.mayGoOn(words)
            }
            guard current == generation else { return }
            state = .idle
            onActivity(.off)
            if isKeepingTalk {
                endTalk(spoken, ending)
                return
            }
            // Read first, because sending a command cancels voice, which forgets the key.
            let isWantedAgain = next != nil
            switch deliver(spoken, ending) {
            case .sent:
                next = nil
                if isWantedAgain { onNotice(Self.alreadySentNotice) }
            case .notSent(let text):
                onDiscarded(text)
                let again = next
                next = nil
                if let again, state == .idle { press(from: again) }
            }
        }
    }

    /// Hands on how a recording ended that took one command after another. A new one starts if it is still wanted.
    private func endTalk(_ spoken: SpokenText, _ ending: Ending) {
        // Read first, because a command that starts now would forget it.
        let again = next
        next = nil
        let isByUser = ending == .released || ending == .askedOff
        let text = spoken.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isByUser, spoken.isFinal {
            onTalkEnded(.complete(text))
        } else {
            onTalkEnded(.unsure(text, notice: ending.longNotice()))
        }
        if isByUser, !hasHeardWords, text.isEmpty { onNotice(ending.notice(hasText: false, from: source)) }
        if let again, state == .idle { press(from: again) }
    }

    /// Whether words that could be sent as they are may still be short of something that changes them: "Google" is often
    /// the start of "Google Chrome", and after "and" or "then" more is coming.
    static func mayGoOn(_ words: String) -> Bool {
        var said = words.lowercased().split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?")) }
        while said.last == "please" { said.removeLast() }
        // First words of longer app names, which recognition may not have finished.
        let starts = ["google", "system", "activity", "microsoft", "visual", "app"]
        return (starts + ["and", "then"]).contains(said.last ?? "")
    }

    /// Sends the text only if it is complete and the user ended the recording.
    private func deliver(_ spoken: SpokenText, _ ending: Ending) -> Delivery {
        var text = spoken.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch ending {
        case .released:
            // The user may say it and click as well.
            if source == .button, case .yes(let rest) = StopListening.read(text, settled: settled) {
                if rest.isEmpty { return .notSent(nil) }
                text = rest
            }
        case .askedOff:
            // Read again, because the final text may say something else.
            guard case .yes(let rest) = StopListening.read(text, settled: settled) else { return keep(text, ending) }
            if rest.isEmpty { return .notSent(nil) }
            text = rest
        case .quiet, .timeLimit, .recognitionStopped, .deviceChanged:
            return keep(text, ending)
        }
        guard !text.isEmpty, spoken.isFinal || mayRunUnfinished(text) else { return keep(text, ending) }
        return onTranscript(text) ? .sent : .notSent(text)
    }

    /// Leaves the text for the user to check, and says why.
    private func keep(_ text: String, _ ending: Ending) -> Delivery {
        if !text.isEmpty { onUnfinishedText(text) }
        let isByUser = ending == .released || ending == .askedOff
        let why = isByUser && !text.isEmpty ? speech.doubt.map { " (\($0))" } ?? "" : ""
        onNotice(ending.notice(hasText: !text.isEmpty, from: source) + why)
        return .notSent(text.isEmpty ? nil : text)
    }
}
