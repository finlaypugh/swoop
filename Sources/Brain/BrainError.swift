import Foundation
import SwoopShared

/// Everything that can go wrong while talking to `claude`.
/// Descriptions are fixed text: raw program output is never included, since it could hold account details.
public enum BrainError: Error, Equatable, Sendable {
    /// The `claude` program was not found.
    case claudeNotFound
    /// The program could not be started.
    case launchFailed
    /// The program stopped before the reply was complete.
    case processExited
    /// The program sent something that is not a JSON object.
    case brokenStream
    /// The reply contained a tool call, or the program had tools switched on. Swoop allows none.
    case toolUse
    /// A line was longer than allowed.
    case oversizeLine
    /// The program started the reply again after part of it had already been handed on.
    case replyRestarted
    /// The reply hit a length limit.
    case replyCutShort
    /// The model declined to answer.
    case refused
    /// This model does not work on the account.
    case modelUnavailable(ModelTier)
    /// `claude` is not signed in.
    case notSignedIn
    /// The subscription's usage limit was reached.
    case usageLimit
    /// Fable was requested before the user agreed to it.
    case fableNotConfirmed
    /// Any other error reported by the program, with its HTTP status if known.
    case failed(status: Int?)
}

extension BrainError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .claudeNotFound: return "Could not find the claude program. Install it, or set its location."
        case .launchFailed: return "Could not start the claude program."
        case .processExited: return "The claude program stopped unexpectedly. It may need updating."
        case .brokenStream: return "The claude program sent something Swoop could not read."
        case .toolUse: return "The reply tried to use a tool, so it was stopped."
        case .oversizeLine: return "The reply was too long, so it was stopped."
        case .replyRestarted: return "The reply was interrupted part-way."
        case .replyCutShort: return "The reply was cut short."
        case .refused: return "Claude declined this request."
        case .modelUnavailable(let tier): return "\(tier.displayName) is not available on this account."
        case .notSignedIn: return "Claude is not signed in. Run claude in Terminal and sign in."
        case .usageLimit: return "The usage limit was reached. Try again later."
        case .fableNotConfirmed: return "Fable needs your approval before its first use."
        case .failed(let status):
            guard let status else { return "Claude reported an error." }
            return "Claude reported an error (\(status))."
        }
    }
}
