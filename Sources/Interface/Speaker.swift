import AVFoundation

/// Reads replies aloud.
@MainActor
protocol SpeechSpeaking: AnyObject {
    func speak(_ text: String)
    func stopSpeaking()
}

@MainActor
final class SystemSpeaker: SpeechSpeaking {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String) {
        stopSpeaking()
        synthesizer.speak(AVSpeechUtterance(string: text))
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }
}
