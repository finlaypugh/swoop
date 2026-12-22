import Foundation
import SwoopShared

/// Reads the front app as an element list, and as a single JPEG when asked.
public actor ScreenReader: ScreenReading {
    private let system: ScreenSystem
    private let keeper: FrameKeeper

    public init() {
        self.init(system: LiveScreenSystem(), source: StreamFrameSource())
    }

    init(system: ScreenSystem, source: FrameSource) {
        self.system = system
        keeper = FrameKeeper(
            source: source,
            now: { ProcessInfo.processInfo.systemUptime },
            sleep: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        )
    }

    public func snapshot() async -> ScreenSnapshot {
        let front = await system.frontApp()
        let allowed = system.isAccessibilityAllowed
        var snapshot = ScreenSnapshot(
            app: front.map { AppInfo(bundleID: $0.bundleID, name: $0.name) },
            isAccessibilityAvailable: allowed,
            isSecureInputActive: system.isSecureInputActive
        )
        // Swoop's own windows are never read.
        if allowed, let front, front.processID != system.ownProcessID {
            let contents = system.readWindow(processID: front.processID)
            snapshot.windowTitle = contents.title
            snapshot.elements = contents.elements
            snapshot.focused = contents.focused
        }
        return snapshot
    }

    public func image() async throws -> ScreenImage {
        guard system.isScreenRecordingAllowed else { throw ScreenReadingError.screenRecordingNotAllowed }
        var window: ScreenRect?
        if let front = await system.frontApp(), front.processID != system.ownProcessID {
            window = system.windowFrame(processID: front.processID)
        }
        let frame = try await keeper.frame(for: window)
        guard let plan = Geometry.plan(
            window: window,
            display: frame.displayFrame,
            frameWidth: frame.image.width,
            frameHeight: frame.image.height
        ) else { throw ScreenReadingError.noFrame }
        return try ImageEncoder.encode(frame.image, plan: plan)
    }

    public func stop() async {
        await keeper.stop()
    }
}
