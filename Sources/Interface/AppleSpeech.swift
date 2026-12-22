import AVFoundation
import Speech

/// Errors from starting the microphone.
enum SpeechError: Error {
    case unavailable
}

/// Holds the text of one recognition, written from Speech's own queue.
private final class Transcript: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var isDone = false
    private var waiter: CheckedContinuation<String, Never>?

    func update(_ newText: String?, final: Bool) {
        lock.lock()
        if let newText, !isDone { text = newText }
        lock.unlock()
        if final { finish() }
    }

    func finish() {
        lock.lock()
        isDone = true
        let waiting = waiter
        waiter = nil
        let result = text
        lock.unlock()
        waiting?.resume(returning: result)
    }

    /// The final text, or what has arrived after `timeout` seconds.
    func result(timeout: Double) async -> String {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isDone {
                let result = text
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            waiter = continuation
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { self.finish() }
        }
    }
}

/// Apple Speech with on-device recognition required, so audio never leaves the Mac.
/// Nothing is written to disk or logged.
@MainActor
final class AppleSpeechRecognizer: SpeechRecognizing {
    private let recognizer = SFSpeechRecognizer(locale: .current)
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var transcript: Transcript?

    var isOnDeviceSupported: Bool {
        recognizer?.supportsOnDeviceRecognition ?? false
    }

    func requestPermission() async -> Bool {
        guard await Self.requestSpeechPermission() else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    private nonisolated static func requestSpeechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func start(onPartial: @escaping @MainActor (String) -> Void) throws {
        cancel()
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw SpeechError.unavailable
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // With no input device, installing a tap would crash.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.unavailable }
        Self.tap(input, format: format, into: request)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }

        let transcript = Transcript()
        task = Self.recognise(request, with: recognizer, into: transcript, onPartial: onPartial)
        self.engine = engine
        self.request = request
        self.transcript = transcript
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

    private nonisolated static func recognise(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        with recognizer: SFSpeechRecognizer,
        into transcript: Transcript,
        onPartial: @escaping @MainActor (String) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            transcript.update(text, final: (result?.isFinal ?? false) || error != nil)
            if let text {
                Task { @MainActor in onPartial(text) }
            }
        }
    }

    func finish() async -> String {
        stopMicrophone()
        request?.endAudio()
        guard let current = transcript else { return "" }
        let text = await current.result(timeout: 2)
        // A newer recording may have started while waiting; leave that one alone.
        if transcript === current { cancel() }
        return text
    }

    func cancel() {
        stopMicrophone()
        task?.cancel()
        transcript?.finish()
        task = nil
        request = nil
        transcript = nil
    }

    private func stopMicrophone() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }
}
