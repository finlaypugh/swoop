import AVFoundation
import CoreAudio
import Speech

/// Passes sound from the audio thread on to whichever request is in use.
private final class SoundFeed: @unchecked Sendable {
    /// About this many seconds of the latest sound go into a new request as well, so that a word which begins just as
    /// the request is replaced is not cut.
    private static let replayed = 0.5
    /// Kept for a new request that comes late.
    private static let kept = 2.0

    // Guarded by `lock`.
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest
    private var recent: [AVAudioPCMBuffer] = []

    init(_ request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        // The engine may use the buffer again.
        let copy = Self.copy(buffer)
        lock.lock()
        defer { lock.unlock() }
        request.append(buffer)
        guard let copy else { return }
        recent.append(copy)
        var length = recent.reduce(0) { $0 + Self.seconds($1) }
        while length > Self.kept, let first = recent.first {
            length -= Self.seconds(first)
            recent.removeFirst()
        }
    }

    /// Returns the request that was in use until now, which was of no use for the last `idle` seconds.
    func replace(
        with new: SFSpeechAudioBufferRecognitionRequest, idle: Double = 0
    ) -> SFSpeechAudioBufferRecognitionRequest {
        lock.lock()
        defer { lock.unlock() }
        let old = request
        request = new
        var length = 0.0
        var latest: [AVAudioPCMBuffer] = []
        for buffer in recent.reversed() where length < Self.replayed + idle {
            length += Self.seconds(buffer)
            latest.append(buffer)
        }
        for buffer in latest.reversed() { new.append(buffer) }
        return old
    }

    /// The microphone is about to change, and the old sound may have another format.
    func forget() {
        lock.lock()
        defer { lock.unlock() }
        recent = []
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (old, new) in zip(from, to) {
            guard let source = old.mData, let target = new.mData else { return nil }
            target.copyMemory(from: source, byteCount: Int(min(old.mDataByteSize, new.mDataByteSize)))
        }
        return copy
    }

    private static func seconds(_ buffer: AVAudioPCMBuffer) -> Double {
        let rate = buffer.format.sampleRate
        return rate > 0 ? Double(buffer.frameLength) / rate : 0
    }
}

/// One use of the microphone that can last several minutes. The microphone runs on while Speech gets one request after
/// another. Closing it touches nothing but itself.
@MainActor
final class LongRecording {
    /// A headset can change the audio format, which stops the engine.
    private static let mostRestarts = 5
    private static let restartDelay = Duration.milliseconds(300)
    /// How long the engine must run without a change.
    private static let steadyTime = Duration.milliseconds(300)
    private static let checkInterval = Duration.seconds(1)
    private static let finishTime = Duration.seconds(2)

    private enum Report: Sendable {
        case speech(LongTranscript.Update, request: Int)
        case deviceChanged(engine: Int)
    }

    private let recognizer: SFSpeechRecognizer
    private let transcript: LongTranscript
    private let onEvent: @MainActor @Sendable (SpeechEvent) -> Void
    private let feed: SoundFeed
    private let sink: AsyncStream<Report>.Continuation
    private let reports: AsyncStream<Report>
    private var engine: AVAudioEngine?
    private var deviceObserver: NSObjectProtocol?
    private var task: SFSpeechRecognitionTask?
    private var reader: Task<Void, Never>?
    private var checks: Task<Void, Never>?
    private var restart: Task<Void, Never>?
    /// Waits before Speech, which ended without a word, gets its next request.
    private var renewal: Task<Void, Never>?
    private var renewalAskedAt = ContinuousClock.now
    /// Tell late reports of an older request or engine apart from those of the present one.
    private var requestNumber = 0
    private var engineNumber = 0
    /// Restarts in a row that did not last.
    private var restarts = 0
    /// The user has been told that Swoop is listening.
    private var isSteady = false
    private var isFinishing = false
    private var isOver = false

    init(recognizer: SFSpeechRecognizer, onEvent: @escaping @MainActor @Sendable (SpeechEvent) -> Void) {
        self.recognizer = recognizer
        self.onEvent = onEvent
        transcript = LongTranscript(onEvent: onEvent)
        feed = SoundFeed(AppleSpeechRecognizer.makeRequest())
        // One stream, so reports are handled in the order they came.
        (reports, sink) = AsyncStream.makeStream(of: Report.self)
    }

    func start() throws {
        try startEngine()
        reader = Task { [weak self, reports] in
            for await report in reports { self?.handle(report) }
        }
        recognise()
        checks = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.checkInterval) } catch { return }
                guard let self else { return }
                self.check()
            }
        }
    }

    func waitUntilSteady() async throws {
        // Every restart takes at most two looks, so this ends.
        for _ in 0..<(2 * Self.mostRestarts + 4) {
            let before = engineNumber
            try await Task.sleep(for: Self.steadyTime)
            if isOver { break }
            if restart == nil, engineNumber == before, engine?.isRunning == true {
                isSteady = true
                restarts = 0
                return
            }
        }
        throw SpeechError.noMicrophone
    }

    /// Stops the microphone at once, then returns Speech's last text.
    func finish() async -> SpokenText {
        isFinishing = true
        // Between two attempts there is nothing to wait for, and words may be missing.
        if restart != nil { transcript.end(isFinal: false) }
        restart?.cancel()
        checks?.cancel()
        stopEngine()
        transcript.soundEnded()
        // Speech has not had the latest sound yet, so it gets it now.
        if renewal != nil { recognise() }
        feed.replace(with: AppleSpeechRecognizer.makeRequest()).endAudio()
        let result = await transcript.result(timeout: Self.finishTime)
        close()
        return result
    }

    func close() {
        isOver = true
        cancelRenewal()
        restart?.cancel()
        checks?.cancel()
        stopEngine()
        task?.cancel()
        task = nil
        sink.finish()
        reader?.cancel()
        reader = nil
        transcript.end(isFinal: false)
    }

    // MARK: Speech

    /// Starts Speech on the request in use.
    private func recognise() {
        requestNumber += 1
        let request = AppleSpeechRecognizer.makeRequest()
        let idle = renewal == nil ? 0 : Self.seconds(renewalAskedAt.duration(to: .now))
        cancelRenewal()
        // What the old request had not worked out is dropped, so this is only done between two phrases.
        let old = feed.replace(with: request, idle: idle)
        task?.cancel()
        old.endAudio()
        task = Self.recognise(request, with: recognizer, as: requestNumber, into: sink)
    }

    private func check() {
        guard !isOver, !isFinishing, restart == nil, renewal == nil, transcript.wantsRenewal(at: .now) else { return }
        renew()
    }

    private func renew() {
        recognise()
        transcript.startAgain()
    }

    private func renew(after delay: Duration) {
        renewalAskedAt = .now
        renewal = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, !self.isOver, !self.isFinishing else { return }
            self.renew()
        }
    }

    private func cancelRenewal() {
        renewal?.cancel()
        renewal = nil
    }

    private static func seconds(_ time: Duration) -> Double {
        Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
    }

    private func handle(_ report: Report) {
        guard !isOver else { return }
        switch report {
        case .speech(let update, let request):
            // Cancelled requests still report, and must not be heard twice.
            guard request == requestNumber else { return }
            if isFinishing {
                transcript.applyLast(update)
                return
            }
            // A request can report its end twice, which must not count as two failures.
            guard restart == nil, renewal == nil else { return }
            switch transcript.apply(update) {
            case .goOn: break
            case .renew: renew()
            case .renewLater(let delay): renew(after: delay)
            case .stop: stop(with: .ended)
            }
        case .deviceChanged(let number):
            // The engine stops itself when a change matters.
            guard number == engineNumber, !isFinishing, restart == nil, engine?.isRunning != true else { return }
            restartEngine()
        }
    }

    /// Ends by itself. `finish` still gives the last text, as not final.
    private func stop(with event: SpeechEvent) {
        cancelRenewal()
        transcript.end(isFinal: false)
        stopEngine()
        checks?.cancel()
        onEvent(event)
    }

    // MARK: The microphone

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // With no input device, installing a tap would crash.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.noMicrophone }
        Self.tap(input, format: format, into: feed)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        engineNumber += 1
        self.engine = engine
        let number = engineNumber
        deviceObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [sink] _ in sink.yield(.deviceChanged(engine: number)) }
    }

    private func restartEngine() {
        guard restarts < Self.mostRestarts else {
            stop(with: .deviceChanged)
            return
        }
        restarts += 1
        cancelRenewal()
        stopEngine()
        feed.forget()
        restart = Task { [weak self] in
            do { try await Task.sleep(for: Self.restartDelay) } catch { return }
            guard !Task.isCancelled, let self, !self.isOver, !self.isFinishing else { return }
            self.restart = nil
            do {
                try self.startEngine()
            } catch {
                self.restartEngine()
                return
            }
            self.recognise()
            // Before the user was told that Swoop is listening, nothing counts as lost.
            if self.isSteady { self.transcript.startAgain(lostSound: true) }
            self.forgetRestarts(of: self.engineNumber)
        }
    }

    /// An engine that lasts has settled, so a change much later gets all its attempts again.
    private func forgetRestarts(of number: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if let self, self.engineNumber == number { self.restarts = 0 }
        }
    }

    private func stopEngine() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    /// Outside the main actor: the block runs on the audio thread.
    private nonisolated static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, into feed: SoundFeed) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in feed.append(buffer) }
    }

    /// Outside the main actor: Speech calls the block on a queue of its own.
    private nonisolated static func recognise(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        with recognizer: SFSpeechRecognizer,
        as number: Int,
        into sink: AsyncStream<Report>.Continuation
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                sink.yield(.speech(.recognised(
                    text: result.bestTranscription.formattedString,
                    isPhraseEnd: result.speechRecognitionMetadata != nil,
                    isFinal: result.isFinal
                ), request: number))
            }
            if let error {
                let problem = error as NSError
                sink.yield(.speech(.failed(domain: problem.domain, code: problem.code), request: number))
            }
        }
    }
}
