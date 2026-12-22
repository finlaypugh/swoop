import Foundation
import SwoopShared

/// What is wrong with the location the user gave for `claude`.
public enum PathProblem: Equatable, Sendable {
    case notAbsolute
    case missing
    case isFolder
    case notExecutable
}

/// Everything that can go wrong while talking to `claude`.
/// Descriptions are fixed text: raw program output is never included, since it could hold account details.
public enum BrainError: Error, Equatable, Sendable {
    /// The `claude` program was not found in the usual places.
    case claudeNotFound
    /// The location the user gave cannot be used.
    case badClaudePath(PathProblem)
    /// The empty working folder could not be made, or is not the user's own.
    case folderUnavailable
    /// The program could not be started.
    case launchFailed
    /// The program ended without any output, with its exit code if known.
    case endedAtOnce(code: Int32?)
    /// The program stopped before the reply was complete, with its exit code if known.
    case processExited(code: Int32?)
    /// The program sent nothing for too long.
    case timedOut
    /// The program sent something that could not be read.
    case brokenStream
    /// The program did not show that it started without tools and add-ons.
    case unsafeStart
    /// The program is using an API key, which is billed, rather than the user's subscription.
    case apiKeyInUse
    /// The reply contained a tool call, or the program had tools switched on. Swoop allows none.
    case toolUse
    /// A line was longer than allowed.
    case oversizeLine
    /// The program started the reply again after part of it had already been handed on.
    case replyRestarted
    /// The reply hit a length limit.
    case replyCutShort
    /// The reply held no commands.
    case emptyReply
    /// The model declined to answer.
    case refused
    /// The conversation no longer fits. Start a new task.
    case contextFull
    /// The request had to go to a new process, but had no `taskSummary` to tell it what came before.
    case missingSummary
    /// The image was empty or had no size.
    case badImage
    /// This model does not work on the account.
    case modelUnavailable(ModelTier)
    /// `claude` is not signed in.
    case notSignedIn
    /// The subscription's usage limit was reached. Holds the reset time if the program gave one.
    case usageLimit(resetsAt: Date?)
    /// Too many requests in a short time.
    case rateLimited
    /// The service is too busy.
    case overloaded
    /// The service could not be reached.
    case offline
    /// There is a problem with payment.
    case billingProblem
    /// Fable was requested without the user's approval.
    case fableNotConfirmed
    /// Any other error reported by the program, with its HTTP status if known.
    case failed(status: Int?)
}

extension BrainError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .claudeNotFound: return "Could not find the claude program. Install it, or set its location."
        case .badClaudePath(.notAbsolute): return "The location of claude must be a full path."
        case .badClaudePath(.missing): return "There is nothing at the location set for claude."
        case .badClaudePath(.isFolder): return "The location set for claude is a folder, not a program."
        case .badClaudePath(.notExecutable): return "The file set as claude cannot be run."
        case .folderUnavailable: return "Could not make an empty folder to run claude in."
        case .launchFailed: return "Could not start the claude program."
        case .endedAtOnce(code: 126?): return "The claude program is not allowed to run (code 126)."
        case .endedAtOnce(code: 127?): return "Something the claude program needs, such as node, was not found (code 127)."
        case .endedAtOnce(let code): return "The claude program ended at once\(Self.note(code)). It may need updating."
        case .processExited(let code): return "The claude program stopped unexpectedly\(Self.note(code))."
        case .timedOut: return "The claude program stopped answering."
        case .brokenStream: return "The claude program sent something Swoop could not read."
        case .unsafeStart: return "The claude program did not confirm that its tools are off, so it was stopped."
        case .apiKeyInUse: return "Claude is using an API key instead of your subscription, so it was stopped."
        case .toolUse: return "The reply tried to use a tool, so it was stopped."
        case .oversizeLine: return "The reply was too long, so it was stopped."
        case .replyRestarted: return "The reply was interrupted part-way."
        case .replyCutShort: return "The reply was cut short."
        case .emptyReply: return "Claude gave an empty reply."
        case .refused: return "Claude declined this request."
        case .contextFull: return "This task has become too long. Start a new one."
        case .missingSummary: return "Swoop lost track of this task. Start it again."
        case .badImage: return "The picture of the screen could not be used."
        case .modelUnavailable(let tier): return "\(tier.displayName) is not available on this account."
        case .notSignedIn: return "Claude is not signed in. Run claude in Terminal and sign in."
        case .usageLimit(let date):
            guard let date else { return "The usage limit was reached. Try again later." }
            return "The usage limit was reached. It resets \(date.formatted(date: .abbreviated, time: .shortened))."
        case .rateLimited: return "Too many requests at once. Try again in a moment."
        case .overloaded: return "Claude is very busy. Try again in a moment."
        case .offline: return "Could not reach Claude. Check your internet connection."
        case .billingProblem: return "Claude reported a billing problem. Check your account."
        case .fableNotConfirmed: return "Fable needs your approval before its first use."
        case .failed(let status):
            guard let status else { return "Claude reported an error." }
            return "Claude reported an error (\(status))."
        }
    }

    private static func note(_ code: Int32?) -> String {
        code.map { " (code \($0))" } ?? ""
    }
}
