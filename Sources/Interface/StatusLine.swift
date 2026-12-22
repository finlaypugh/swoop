import SwoopDesign
import SwoopShared

/// The text, tone and symbol of the command bar's status row.
struct StatusLine: Equatable {
    var text: String
    var tone: StatusTone
    var symbol: String?

    /// What the command bar shows: the voice session while there is one, otherwise the status.
    static func make(
        status: AssistantStatus,
        isListening: Bool,
        heard: String,
        isFinishing: Bool = false
    ) -> StatusLine {
        if isListening {
            return StatusLine(text: heard.isEmpty ? "Listening" : heard, tone: .neutral, symbol: "mic.fill")
        }
        if isFinishing {
            return StatusLine(text: "Finishing what you said", tone: .neutral, symbol: "ellipsis.circle")
        }
        return make(status: status)
    }

    /// The status alone, whatever the voice session is doing.
    static func make(status: AssistantStatus) -> StatusLine {
        switch status {
        case .idle:
            return StatusLine(text: "Ready", tone: .neutral, symbol: "circle")
        case .listening:
            return StatusLine(text: "Listening", tone: .neutral, symbol: "mic.fill")
        case .thinking:
            return StatusLine(text: "Thinking", tone: .neutral, symbol: "ellipsis.circle")
        case .acting(let what):
            return StatusLine(text: what, tone: .neutral, symbol: "cursorarrow.rays")
        case .awaitingConfirmation:
            return StatusLine(text: "Waiting for your answer", tone: .warning, symbol: nil)
        case .paused(let why):
            return StatusLine(text: why.isEmpty ? "Paused" : "Paused: \(why)", tone: .warning, symbol: "pause.circle")
        case .finished(let text):
            return StatusLine(text: text.isEmpty ? "Done" : text, tone: .success, symbol: nil)
        case .failed(let text):
            return StatusLine(text: text.isEmpty ? "Something went wrong" : text, tone: .danger, symbol: nil)
        }
    }
}

extension AssistantStatus {
    /// A task is under way, so Stop ends it. Escape does too, except that with a confirmation up it only
    /// refuses the question.
    var isTaskRunning: Bool {
        switch self {
        case .thinking, .acting, .awaitingConfirmation, .paused: return true
        case .idle, .listening, .finished, .failed: return false
        }
    }

    /// Swoop may be about to click or type.
    var isBusy: Bool {
        switch self {
        case .thinking, .acting: return true
        case .idle, .listening, .awaitingConfirmation, .paused, .finished, .failed: return false
        }
    }

    /// A new command can be sent. Not while paused: the user first resumes or stops that task.
    var acceptsCommands: Bool {
        switch self {
        case .idle, .listening, .finished, .failed: return true
        case .thinking, .acting, .awaitingConfirmation, .paused: return false
        }
    }

    var confirmation: ConfirmationRequest? {
        if case .awaitingConfirmation(let request) = self { return request }
        return nil
    }
}
