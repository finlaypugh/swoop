import AVFoundation
import Speech

/// Something Speech or the audio engine reported, in the order it happened.
enum SpeechUpdate: Equatable, Sendable {
    case recognised(text: String?, isFinal: Bool, failed: Bool)
    /// The audio device changed or went away.
    case deviceChanged
}

/// The text of one recognition. A text counts as final only when Speech said so without an error.
///
/// Speech may start its text again after a pause and drop the earlier words. Those are kept here, and the
/// result is then never final, so the user checks it before it is sent.
@MainActor
final class Transcript {
    /// Longer without news than this counts as a pause.
    static let pause: Duration = .seconds(1)

    /// Words from before Speech started again.
    private var earlier = ""
    private var latest = ""
    private var latestTime: ContinuousClock.Instant?
    /// The microphone had to be started again, so the first words may be missing.
    private var hasLostStart = false
    /// Why the result is not final, if it is not.
    private(set) var doubt: String?
    private var text: String { earlier.isEmpty ? latest : earlier + " " + latest }
    private var ending: SpokenText?
    private var waiter: CheckedContinuation<SpokenText, Never>?

    /// Takes in an update and returns what the voice session should hear about it.
    func apply(_ update: SpeechUpdate, at time: ContinuousClock.Instant = .now) -> SpeechEvent? {
        guard ending == nil else { return nil }
        guard case .recognised(let newText, let isFinal, let failed) = update else { return .deviceChanged }
        // An empty ending after some words means that something was lost.
        let lostWords = (newText ?? "").isEmpty && !text.isEmpty
        if let newText, !newText.isEmpty { take(newText, at: time) }
        guard isFinal || failed else { return .partial(text) }
        if failed {
            doubt = "speech recognition reported an error"
        } else if lostWords {
            doubt = "the ending came back empty"
        } else if !earlier.isEmpty {
            doubt = "speech recognition started the text again"
        } else if hasLostStart {
            doubt = "the microphone changed at the start"
        }
        end(isFinal: isFinal && !failed && !lostWords && earlier.isEmpty && !hasLostStart)
        return .ended
    }

    /// Carries on after a change of microphone. False once there are words, because the ones that follow could then
    /// read as if nothing were missing between them. Before the user was told that Swoop is listening, nothing counts
    /// as lost.
    func startAgain(isListening: Bool) -> Bool {
        guard ending == nil, text.isEmpty else { return false }
        if isListening { hasLostStart = true }
        return true
    }

    private func take(_ newText: String, at time: ContinuousClock.Instant) {
        let afterPause = latestTime.map { time - $0 >= Self.pause } ?? false
        if Self.startsAgain(newText, after: latest, afterPause: afterPause) { earlier = text }
        latest = newText
        latestTime = time
    }

    /// Whether `new` leaves out what was heard before, rather than continuing or correcting it. When in doubt it
    /// says yes after a pause, which only costs the user a look at the text.
    static func startsAgain(_ new: String, after old: String, afterPause: Bool) -> Bool {
        let (newWords, oldWords) = (words(new), words(old))
        guard let newFirst = newWords.first, let oldFirst = oldWords.first else { return false }
        let newLength = newWords.joined().count
        let oldLength = oldWords.joined().count
        if afterPause {
            let hasSameStart = newFirst.hasPrefix(oldFirst) || oldFirst.hasPrefix(newFirst)
            return !hasSameStart || newLength * 4 < oldLength * 3
        }
        let isMuchShorter = oldLength >= 12 && newLength * 2 <= oldLength
        let sharesNothing = oldWords.count >= 2 && Set(newWords).isDisjoint(with: oldWords)
        return isMuchShorter || sharesNothing
    }

    /// Lowercase words without punctuation, which Speech often corrects.
    private static func words(_ text: String) -> [String] {
        text.lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map { word in String(word.filter { $0.isLetter || $0.isNumber }) }
            .filter { !$0.isEmpty }
    }

    func end(isFinal: Bool) {
        guard ending == nil else { return }
        let result = SpokenText(text: text, isFinal: isFinal)
        ending = result
        waiter?.resume(returning: result)
        waiter = nil
    }

    /// The final text, or what has arrived after `timeout`, marked as not final. It does not wait past `sooner` when
    /// the words heard by then are already enough. Call it once.
    func result(
        timeout: Duration, sooner: Duration = .zero,
        isEnough: @escaping @MainActor @Sendable (String) -> Bool = { _ in false }
    ) async -> SpokenText {
        if let ending { return ending }
        let timer = Task {
            try? await Task.sleep(for: sooner)
            if !isEnough(text) { try? await Task.sleep(for: timeout - sooner) }
            if ending == nil, !Task.isCancelled { doubt = "no final answer in time" }
            end(isFinal: false)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { waiter = $0 }
    }
}

/// Finds a language to recognise when the Mac's exact language and region pair is not on Speech's list.
enum SpeechLocale {
    /// The supported locales with the same language and script: first the same region, then the language's
    /// usual region, then the others.
    static func candidates(for current: Locale, supported: Set<Locale>) -> [Locale] {
        let wanted = full(current.language)
        let usual = full(Locale.Language(languageCode: wanted.languageCode, script: wanted.script))
        func rank(_ locale: Locale) -> Int {
            let region = full(locale.language).region
            if region == wanted.region { return 0 }
            return region == usual.region ? 1 : 2
        }
        return supported
            .filter {
                let language = full($0.language)
                return language.languageCode == wanted.languageCode && language.script == wanted.script
            }
            .sorted { (rank($0), $0.identifier) < (rank($1), $1.identifier) }
    }

    /// The language with its script and region filled in.
    private static func full(_ language: Locale.Language) -> Locale.Language {
        Locale.Language(identifier: language.maximalIdentifier)
    }
}

/// One use of the microphone. Closing it touches nothing but itself, so a late finish cannot end a newer one.
@MainActor
private final class Recording {
    /// A headset can change the audio format just after its microphone comes on, which stops the engine.
    private static let mostRestarts = 5
    private static let restartDelay = Duration.milliseconds(300)
    /// How long the engine must run without a change. A headset's change comes about 100 ms after the start.
    private static let steadyTime = Duration.milliseconds(300)

    let transcript = Transcript()
    private var request = AppleSpeechRecognizer.makeRequest()
    private var recognizer: SFSpeechRecognizer?
    private var restarts = 0
    private var restart: Task<Void, Never>?
    /// The user has been told that Swoop is listening.
    private var isSteady = false
    /// Closed, or ended by itself.
    private var isOver = false
    private let onEvent: @MainActor @Sendable (SpeechEvent) -> Void
    private var engine: AVAudioEngine?
    private var task: SFSpeechRecognitionTask?
    private var reader: Task<Void, Never>?
    private var deviceObserver: NSObjectProtocol?

    init(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) {
        self.onEvent = onEvent
    }

    func start(with recognizer: SFSpeechRecognizer) throws {
        self.recognizer = recognizer
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // With no input device, installing a tap would crash.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.noMicrophone }
        Self.tap(input, format: format, into: request)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine

        // One stream, so updates are handled in the order they came.
        let (updates, sink) = AsyncStream.makeStream(of: SpeechUpdate.self)
        deviceObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in sink.yield(.deviceChanged) }
        reader = Task { [weak self] in
            for await update in updates { self?.handle(update) }
        }
        task = Self.recognise(request, with: recognizer, into: sink)
    }

    func waitUntilSteady() async throws {
        // Every restart takes at most two looks, so this ends.
        for _ in 0..<(2 * Self.mostRestarts + 4) {
            let before = restarts
            try await Task.sleep(for: Self.steadyTime)
            if isOver { break }
            if restart == nil, restarts == before, engine?.isRunning == true {
                isSteady = true
                return
            }
        }
        throw SpeechError.noMicrophone
    }

    func endAudio() {
        // Between two attempts there is nothing to wait for.
        if restart != nil { transcript.end(isFinal: false) }
        restart?.cancel()
        stopMicrophone()
        request.endAudio()
    }

    func close() {
        isOver = true
        restart?.cancel()
        stopMicrophone()
        task?.cancel()
        task = nil
        reader?.cancel()
        reader = nil
        transcript.end(isFinal: false)
    }

    private func handle(_ update: SpeechUpdate) {
        // Left over from before a restart.
        guard restart == nil else { return }
        if update == .deviceChanged {
            // The engine stops itself when a change matters.
            if engine?.isRunning ?? true { return }
            if restarts < Self.mostRestarts, transcript.startAgain(isListening: isSteady) {
                startOver()
                return
            }
        }
        report(update)
    }

    private func report(_ update: SpeechUpdate) {
        guard let event = transcript.apply(update) else { return }
        switch event {
        case .partial, .long: break
        case .ended, .deviceChanged: isOver = true
        }
        onEvent(event)
    }

    private func startOver() {
        restarts += 1
        stopMicrophone()
        task?.cancel()
        task = nil
        reader?.cancel()
        reader = nil
        restart = Task { [weak self] in
            do { try await Task.sleep(for: Self.restartDelay) } catch { return }
            guard !Task.isCancelled, let self, let recognizer = self.recognizer else { return }
            self.restart = nil
            self.request = AppleSpeechRecognizer.makeRequest()
            do {
                try self.start(with: recognizer)
            } catch {
                self.report(.deviceChanged)
            }
        }
    }

    private func stopMicrophone() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    /// Outside the main actor: the block runs on the audio thread.
    private nonisolated static func tap(
        _ input: AVAudioInputNode,
        format: AVAudioFormat,
        into request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    /// Outside the main actor: Speech calls the block on a queue of its own.
    private nonisolated static func recognise(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        with recognizer: SFSpeechRecognizer,
        into sink: AsyncStream<SpeechUpdate>.Continuation
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            sink.yield(.recognised(
                text: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                failed: error != nil
            ))
        }
    }
}

/// Apple Speech with on-device recognition required, so audio never leaves the Mac.
/// Nothing is written to disk or logged.
@MainActor
final class AppleSpeechRecognizer: SpeechRecognizing {
    private var recognizer: SFSpeechRecognizer?
    private var recording: Recording?
    private var long: LongRecording?
    private(set) var doubt: String?

    var isOnDeviceSupported: Bool { onDeviceRecognizer() != nil }

    func requestPermission() async -> VoicePermission {
        guard await Self.requestSpeechPermission() else { return .speechDenied }
        return await AVCaptureDevice.requestAccess(for: .audio) ? .granted : .microphoneDenied
    }

    func start(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws {
        cancel()
        guard let recognizer = onDeviceRecognizer(), recognizer.isAvailable else {
            throw SpeechError.recognitionUnavailable
        }
        let recording = Recording(onEvent: onEvent)
        try recording.start(with: recognizer)
        self.recording = recording
    }

    func startLong(onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) throws {
        cancel()
        guard let recognizer = onDeviceRecognizer(), recognizer.isAvailable else {
            throw SpeechError.recognitionUnavailable
        }
        let recording = LongRecording(recognizer: recognizer, onEvent: onEvent)
        try recording.start()
        long = recording
    }

    func waitUntilSteady() async throws {
        if let long { return try await long.waitUntilSteady() }
        guard let recording else { throw SpeechError.noMicrophone }
        try await recording.waitUntilSteady()
    }

    func finish(hurryIf isEnough: @escaping @MainActor @Sendable (String) -> Bool) async -> SpokenText {
        if let current = long {
            let result = await current.finish()
            if long === current { long = nil }
            return result
        }
        guard let current = recording else { return SpokenText(text: "", isFinal: false) }
        current.endAudio()
        let result = await current.transcript.result(
            timeout: .seconds(2), sooner: .milliseconds(400), isEnough: isEnough)
        doubt = current.transcript.doubt
        current.close()
        // A newer recording may have started while waiting; leave that one alone.
        if recording === current { recording = nil }
        return result
    }

    func cancel() {
        recording?.close()
        recording = nil
        long?.close()
        long = nil
    }

    static func makeRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        return request
    }

    /// Looks again each time until one is found, because the user may add a language while Swoop runs.
    private func onDeviceRecognizer() -> SFSpeechRecognizer? {
        if let recognizer, recognizer.supportsOnDeviceRecognition { return recognizer }
        recognizer = SpeechLocale.candidates(for: .current, supported: SFSpeechRecognizer.supportedLocales())
            .lazy
            .compactMap { SFSpeechRecognizer(locale: $0) }
            .first { $0.supportsOnDeviceRecognition }
        return recognizer
    }

    private nonisolated static func requestSpeechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}
