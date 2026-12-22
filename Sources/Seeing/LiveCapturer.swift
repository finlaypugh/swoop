import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import SwoopShared

/// ScreenCaptureKit, at up to 5 frames a second.
struct LiveCapturer: ScreenCapturing {
    func prepare(for window: ScreenRect?) async throws -> any PreparedCapture {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw CaptureFailure.reason(for: error)
        }
        let frames = content.displays.map { display -> ScreenRect in
            let frame = display.frame
            return ScreenRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
        }
        let main = content.displays.firstIndex { $0.displayID == CGMainDisplayID() }
        guard let index = Geometry.displayIndex(for: window, displays: frames) ?? main
        else { throw ScreenReadingError.noDisplay }

        let own = content.applications.filter { app in
            Self.isSwoop(
                processID: app.processID, bundleID: app.bundleIdentifier,
                ownProcessID: ProcessInfo.processInfo.processIdentifier, ownBundleID: Bundle.main.bundleIdentifier)
        }
        // Leaving out the app, rather than its windows, also leaves out windows it opens later.
        let filter = SCContentFilter(display: content.displays[index], excludingApplications: own, exceptingWindows: [])
        let target = CaptureTarget(
            displayID: content.displays[index].displayID, displayFrame: frames[index], excludesSwoop: !own.isEmpty)
        return LivePreparedCapture(filter: filter, target: target)
    }

    func isSwoopOnScreen() -> Bool {
        !WindowList.onScreen(processID: ProcessInfo.processInfo.processIdentifier).isEmpty
    }

    /// Also true for a second copy of Swoop.
    static func isSwoop(processID: Int32, bundleID: String, ownProcessID: Int32, ownBundleID: String?) -> Bool {
        processID == ownProcessID || (!bundleID.isEmpty && bundleID == ownBundleID)
    }
}

/// Immutable; the filter is only read.
private final class LivePreparedCapture: PreparedCapture, @unchecked Sendable {
    let target: CaptureTarget
    private let filter: SCContentFilter

    init(filter: SCContentFilter, target: CaptureTarget) {
        self.filter = filter
        self.target = target
    }

    func start(into box: FrameBox) async throws -> any CaptureSession {
        let scale = Double(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.width = Int((target.displayFrame.width * scale).rounded())
        configuration.height = Int((target.displayFrame.height * scale).rounded())
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.queueDepth = 5
        let stream = SCStream(filter: filter, configuration: configuration, delegate: box)
        do {
            try stream.addStreamOutput(box, type: .screen, sampleHandlerQueue: DispatchQueue(label: "swoop.capture"))
            try await stream.startCapture()
        } catch {
            throw CaptureFailure.reason(for: error)
        }
        return LiveCaptureSession(stream: stream)
    }
}

/// `SCStream` may be used from any thread.
private final class LiveCaptureSession: CaptureSession, @unchecked Sendable {
    private let stream: SCStream

    init(stream: SCStream) {
        self.stream = stream
    }

    func stop() async {
        // Fails only when the stream has already stopped.
        try? await stream.stopCapture()
    }
}

enum CaptureFailure {
    /// Turns an error of ScreenCaptureKit into the reason shown to the caller.
    static func reason(for error: Error) -> ScreenReadingError {
        guard let code = (error as? SCStreamError)?.code else { return .noFrame }
        switch code {
        case .userDeclined: return .screenRecordingNotAllowed
        case .userStopped: return .stoppedByUser
        case .noDisplayList: return .noDisplay
        default: return .noFrame
        }
    }
}
