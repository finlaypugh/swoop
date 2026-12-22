/// Why an image could not be made.
public enum ScreenReadingError: Error, Equatable, Sendable {
    /// Screen recording has not been allowed.
    case screenRecordingNotAllowed
    /// There is no display to capture.
    case noDisplay
    /// The capture produced no frame in time, or was stopped.
    case noFrame
    /// The user ended the capture from the system's own menu. It stays off until `ScreenReader.stop()` ends the task.
    case stoppedByUser
    /// The frame could not be turned into a JPEG.
    case encodingFailed
}
