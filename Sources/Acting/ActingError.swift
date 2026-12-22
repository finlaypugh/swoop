import Foundation

/// Why an action was refused or failed.
public enum ActingError: Error, Equatable, LocalizedError {
    /// The user pressed Escape twice. Nothing runs until the gate is reset.
    case stopped
    /// The user touched the mouse or keyboard. Nothing runs until the gate is reset.
    case paused
    /// Secure keyboard entry is on, so no keys are sent.
    case secureInputActive
    case unsupportedKey(String)
    case invalidAction(String)
    case appNotFound(String)
    case appNotRunning(String)
    case appRefused(String)
    case eventUnavailable

    public var errorDescription: String? {
        switch self {
        case .stopped: return "Stopped by double Escape."
        case .paused: return "Paused because you used the mouse or keyboard."
        case .secureInputActive: return "Secure keyboard entry is on, so Swoop will not type or press keys."
        case .unsupportedKey(let key): return "Swoop cannot press the key \"\(key)\" with this keyboard layout."
        case .invalidAction(let why): return "Swoop cannot do that: \(why)."
        case .appNotFound(let name): return "No app called \"\(name)\" was found."
        case .appNotRunning(let name): return "\"\(name)\" is not running."
        case .appRefused(let name): return "\"\(name)\" did not accept the request."
        case .eventUnavailable: return "macOS would not create the input event."
        }
    }
}
