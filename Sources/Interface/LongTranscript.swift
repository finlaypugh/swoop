import Foundation

/// Follows Speech through a recording of several minutes: hands its text on as it is, and says when Speech needs a fresh
/// request. It never decides what a command is.
///
/// Speech may end by itself after silence or about a minute, and may start its text again after a pause. So it gets a new
/// request between two phrases, when nothing is being said. The microphone runs on meanwhile.
@MainActor
final class LongTranscript {
    enum Update: Equatable, Sendable {
        /// `isPhraseEnd` when Speech marked the end of a phrase.
        case recognised(text: String, isPhraseEnd: Bool, isFinal: Bool)
        case failed(domain: String, code: Int)
    }

    /// What the recording must do about an update.
    enum Step: Equatable, Sendable {
        case goOn
        /// Give Speech a new request.
        case renew
        /// The same after a moment, because Speech ended without having heard a word and may do so again.
        case renewLater(Duration)
        /// Speech cannot go on, or words were lost in the middle.
        case stop
    }

    /// A request older than this is replaced at the next pause.
    static let longestUse = Duration.seconds(45)
    /// Without a sign from Speech, this long without a new word is a pause between two phrases.
    static let pause = Duration.seconds(2)
    /// Speech gave up this often in `quickly` without hearing a word: it does not work.
    static let mostFailures = 3
    static let quickly = Duration.seconds(10)
    /// The wait after the first failure. It grows with each one.
    static let retryDelay = Duration.milliseconds(300)

    /// The text of the present request.
    private(set) var text = ""
    private var isPhraseOver = false
    /// Speech failed along the way for another reason than silence, so the recording cannot end as complete.
    private var mayHaveLostWords = false
    private var changedAt: ContinuousClock.Instant
    private var requestedAt: ContinuousClock.Instant
    /// When Speech last ended by itself without a word.
    private var failures: [ContinuousClock.Instant] = []
    private var ending: SpokenText?
    private var waiter: CheckedContinuation<SpokenText, Never>?
    private let onEvent: @MainActor (SpeechEvent) -> Void

    init(at now: ContinuousClock.Instant = .now, onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        changedAt = now
        requestedAt = now
        self.onEvent = onEvent
    }

    /// Nobody is in the middle of a phrase.
    func isBetweenPhrases(at now: ContinuousClock.Instant) -> Bool {
        text.isEmpty || isPhraseOver || changedAt.duration(to: now) >= Self.pause
    }

    /// Whether the request has been in use for long and can be replaced without losing a word.
    func wantsRenewal(at now: ContinuousClock.Instant) -> Bool {
        requestedAt.duration(to: now) >= Self.longestUse && isBetweenPhrases(at: now)
    }

    /// Takes in what the present request reported. Results of older requests must be dropped before.
    func apply(_ update: Update, at now: ContinuousClock.Instant = .now) -> Step {
        guard ending == nil else { return .goOn }
        switch update {
        case .recognised(let new, let isPhraseEnd, let isFinal):
            take(new, at: now)
            if isPhraseEnd || isFinal {
                isPhraseOver = true
                onEvent(.long(.words(text, .phraseEnd)))
            } else if !new.isEmpty {
                onEvent(.long(.words(text, .partial)))
            }
            guard isFinal else { return .goOn }
            return renewal(at: now)
        case .failed(let domain, let code):
            // Siri and Dictation are switched off. Trying again would go on for ever.
            if domain == "kLSRErrorDomain", code == 201 { return .stop }
            guard isBetweenPhrases(at: now) else { return .stop }
            if !Self.isNoSpeech(domain, code) { mayHaveLostWords = true }
            return renewal(at: now)
        }
    }

    private static func isNoSpeech(_ domain: String, _ code: Int) -> Bool {
        domain == "kAFAssistantErrorDomain" && code == 1110
    }

    private func take(_ new: String, at now: ContinuousClock.Instant) {
        // An empty text takes nothing back.
        guard !new.isEmpty, new != text else { return }
        text = new
        isPhraseOver = false
        changedAt = now
    }

    /// Speech ended by itself.
    private func renewal(at now: ContinuousClock.Instant) -> Step {
        if text.isEmpty {
            failures = failures.filter { $0.duration(to: now) < Self.quickly } + [now]
            if failures.count >= Self.mostFailures { return .stop }
            return .renewLater(Self.retryDelay * failures.count)
        }
        failures = []
        return .renew
    }

    /// Speech has a new request. `lostSound` when the microphone was away as well.
    func startAgain(at now: ContinuousClock.Instant = .now, lostSound: Bool = false) {
        guard ending == nil else { return }
        text = ""
        isPhraseOver = false
        changedAt = now
        requestedAt = now
        onEvent(.long(lostSound ? .soundLost : .startedAgain))
    }

    // MARK: The last words

    /// The user has finished, and no more sound comes. After a pause nothing was cut off, also where Speech does not mark
    /// the end of a phrase.
    func soundEnded(at now: ContinuousClock.Instant = .now) {
        if isBetweenPhrases(at: now) { isPhraseOver = true }
    }

    /// Takes in what comes after the sound has ended.
    func applyLast(_ update: Update, at now: ContinuousClock.Instant = .now) {
        guard ending == nil else { return }
        switch update {
        case .recognised(let new, let isPhraseEnd, let isFinal):
            let wasOver = text.isEmpty || isPhraseOver
            take(new, at: now)
            if isPhraseEnd { isPhraseOver = true }
            // An empty ending after words that were not finished means that something was lost.
            if isFinal { end(isFinal: (!new.isEmpty || wasOver) && !mayHaveLostWords) }
        case .failed(let domain, let code):
            // With nothing left to hear, Speech reports that as an error. After any other one, words may be missing.
            let isOver = text.isEmpty || isPhraseOver
            end(isFinal: isOver && Self.isNoSpeech(domain, code) && !mayHaveLostWords)
        }
    }

    func end(isFinal: Bool) {
        guard ending == nil else { return }
        let result = SpokenText(text: text, isFinal: isFinal)
        ending = result
        waiter?.resume(returning: result)
        waiter = nil
    }

    /// The last text of the present request. Call it once.
    func result(timeout: Duration) async -> SpokenText {
        if let ending { return ending }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            // Speech may still have been working on more.
            end(isFinal: false)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { waiter = $0 }
    }
}
