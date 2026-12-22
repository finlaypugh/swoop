import CoreMedia
import Foundation
import ScreenCaptureKit

/// Receives stream callbacks and holds the newest frame.
final class FrameBox: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var confirmedAt = -Double.infinity
    private var reason: ScreenReadingError?

    /// Why the stream stopped, or nil while it runs.
    var stopReason: ScreenReadingError? { lock.withLock { reason } }

    /// The newest frame, if it shows the screen as it was at `requested` or later. Any frame of a stream that only
    /// started after that does.
    func freshBuffer(since requested: Double, startedAt: Double) -> CVPixelBuffer? {
        lock.withLock {
            guard reason == nil, startedAt >= requested || confirmedAt >= requested else { return nil }
            return latest
        }
    }

    /// Drops the frame. The first reason is kept.
    func markStopped(_ new: ScreenReadingError) {
        lock.withLock {
            reason = reason ?? new
            latest = nil
        }
    }

    /// `displayTime` is when the frame was on screen, `now` when it was delivered, both in system uptime.
    func receive(_ status: SCFrameStatus, pixels: CVPixelBuffer?, displayTime: Double?, now: Double) {
        lock.withLock {
            guard reason == nil else { return }
            switch status {
            case .complete:
                guard let pixels else { return }
                latest = pixels
                // Without a time, assume the frame waited for a whole interval.
                confirmedAt = min(displayTime ?? now - 0.2, now)
            case .idle:
                // Nothing has changed since the last frame, so that one is current.
                confirmedAt = now
            case .blank, .suspended:
                latest = nil
            default:
                break
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw)
        else { return }
        let hostTime = attachments.first?[.displayTime] as? UInt64
        receive(
            status,
            pixels: CMSampleBufferGetImageBuffer(sampleBuffer),
            displayTime: hostTime.map { CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits($0)) },
            now: ProcessInfo.processInfo.systemUptime
        )
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        markStopped(CaptureFailure.reason(for: error))
    }
}
