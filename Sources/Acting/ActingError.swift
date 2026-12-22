import Foundation

/// Why an action was refused or failed.
///
/// It does not say how much was done: a message may already have been sent when a pause is reported. After any error,
/// look at the screen again and never simply repeat the action.
public enum ActingError: Error, Equatable, LocalizedError {
    /// The user stopped Swoop. Only a new task can act again.
    case stopped
    /// The user touched the mouse or keyboard. Nothing runs until the user resumes.
    case paused
    /// The action belongs to a task, or a part of one, that was replaced by a newer `begin`.
    case superseded
    /// Nobody is watching for double Escape, so nothing may run.
    case notMonitoring
    /// Practice mode was switched on or off since `begin`.
    case practiceModeChanged
    /// Secure keyboard entry is on. It hides Escape from Swoop, so nothing is done at all.
    case secureInputActive
    /// The action would have gone to one of Swoop's own windows, or that could not be ruled out.
    case ownWindow
    /// There is a password field at the place of the click.
    case passwordField
    /// It could not be found out what is at the place of the click, so it may be a password field.
    case placeUnreadable
    /// The app in front is not the one that was checked, or it is unknown which app is there.
    case focusChanged
    /// macOS does not let Swoop send input.
    case inputNotAllowed
    case unsupportedKey(String)
    case layoutUnavailable
    case invalidAction(String)
    case appNotFound(String)
    /// The app was not found, but some folders could not be read.
    case appFoldersUnreadable(String)
    case appNotRunning(String)
    case appRefused(String)
    /// The app did not open in time. It may still do so.
    case appTooSlow(String)
    case appNotInFront(String)
    /// The app was asked to quit and has not done so yet.
    case appStillRunning(String)
    case eventUnavailable

    public var errorDescription: String? {
        switch self {
        case .stopped: return "Stopped."
        case .paused: return "Paused because you used the mouse or keyboard."
        case .superseded: return "Not finished, because the task has moved on since."
        case .notMonitoring: return "Swoop cannot see double Escape right now, so it will not act."
        case .practiceModeChanged: return "Not finished, because practice mode was switched."
        case .secureInputActive: return "Secure keyboard entry is on, which hides Escape, so Swoop will not act."
        case .ownWindow: return "Swoop does not act where one of its own windows is, or may be."
        case .passwordField: return "There is a password field there, so Swoop did not click."
        case .placeUnreadable: return "Swoop could not check what is there, so it did not click."
        case .focusChanged: return "Another app came to the front, so Swoop sent no more keys."
        case .inputNotAllowed: return "Swoop needs Accessibility permission to use the mouse and keyboard."
        case .unsupportedKey(let key): return "Swoop cannot press the key \"\(key)\" with this keyboard layout."
        case .layoutUnavailable: return "Swoop could not read the keyboard layout."
        case .invalidAction(let why): return "Swoop cannot do that: \(why)."
        case .appNotFound(let name): return "No app called \"\(name)\" was found."
        case .appFoldersUnreadable(let name): return "\"\(name)\" was not found, but not every app folder could be read."
        case .appNotRunning(let name): return "\"\(name)\" is not running."
        case .appRefused(let name): return "\"\(name)\" did not accept the request."
        case .appTooSlow(let name): return "\"\(name)\" did not open in time."
        case .appNotInFront(let name): return "\"\(name)\" was opened but did not come to the front."
        case .appStillRunning(let name): return "\"\(name)\" was asked to quit but is still running. It may be asking to save."
        case .eventUnavailable: return "macOS would not create the input event."
        }
    }
}
