import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit
import SwoopShared

/// A ScreenCaptureKit stream of one display at up to 5 frames a second. Only the newest frame is held, in memory.
actor StreamFrameSource: FrameSource {
    private struct Running {
        var stream: SCStream
        var box: FrameBox
        var displayID: CGDirectDisplayID
        var displayFrame: ScreenRect
        var excludesSwoop: Bool
    }

    private var running: Running?
    private var generation = 0
    private let context = CIContext()

    func frame(for window: ScreenRect?) async throws -> CapturedFrame {
        let requested = ProcessInfo.processInfo.systemUptime
        let current = try await start(for: window)
        // An unchanged screen is reported as "idle", which also confirms the held frame is current.
        let deadline = requested + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            if current.box.confirmedAt >= requested, current.box.buffer != nil { break }
            if current.box.isStopped { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard !current.box.isStopped, let buffer = current.box.buffer else {
            await stop()
            throw ScreenReadingError.noFrame
        }
        let picture = CIImage(cvPixelBuffer: buffer)
        guard let image = context.createCGImage(picture, from: picture.extent) else {
            throw ScreenReadingError.encodingFailed
        }
        return CapturedFrame(image: image, displayFrame: current.displayFrame)
    }

    func stop() async {
        generation += 1
        guard let old = running else { return }
        running = nil
        // Fails only when the stream has already stopped.
        try? await old.stream.stopCapture()
    }

    /// Reuses the running stream when it shows the right display and leaves Swoop out; otherwise starts one.
    private func start(for window: ScreenRect?) async throws -> Running {
        let startingGeneration = generation
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let frames = content.displays.map { Self.screenRect($0.frame) }
        let main = content.displays.firstIndex { $0.displayID == CGMainDisplayID() }
        guard let index = Geometry.displayIndex(for: window, displays: frames) ?? main, index < frames.count
        else { throw ScreenReadingError.noDisplay }
        let display = content.displays[index]
        let ownID = ProcessInfo.processInfo.processIdentifier
        let own = content.applications.filter { $0.processID == ownID }

        if let running, !running.box.isStopped, running.displayID == display.displayID,
           running.displayFrame == frames[index], running.excludesSwoop || own.isEmpty {
            return running
        }
        await stop()

        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let scale = Double(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = Int((frames[index].width * scale).rounded())
        configuration.height = Int((frames[index].height * scale).rounded())
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.queueDepth = 5

        let box = FrameBox()
        let stream = SCStream(filter: filter, configuration: configuration, delegate: box)
        try stream.addStreamOutput(box, type: .screen, sampleHandlerQueue: DispatchQueue(label: "swoop.capture"))
        try await stream.startCapture()
        // `stop` bumps the generation once above; any further change means someone else stopped or restarted.
        guard generation <= startingGeneration + 1, running == nil else {
            try? await stream.stopCapture()
            throw ScreenReadingError.noFrame
        }
        let started = Running(
            stream: stream,
            box: box,
            displayID: display.displayID,
            displayFrame: frames[index],
            excludesSwoop: !own.isEmpty
        )
        running = started
        return started
    }

    private static func screenRect(_ rect: CGRect) -> ScreenRect {
        ScreenRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}

/// Receives stream callbacks and holds the newest frame.
private final class FrameBox: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var confirmed = 0.0
    private var stopped = false

    var buffer: CVPixelBuffer? { lock.withLock { latest } }
    var confirmedAt: Double { lock.withLock { confirmed } }
    var isStopped: Bool { lock.withLock { stopped } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw)
        else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let pixels = CMSampleBufferGetImageBuffer(sampleBuffer)
        lock.withLock {
            switch status {
            case .complete:
                if let pixels {
                    latest = pixels
                    confirmed = now
                }
            case .idle:
                confirmed = now
            case .blank, .suspended:
                latest = nil
            default:
                break
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock {
            stopped = true
            latest = nil
        }
    }
}
