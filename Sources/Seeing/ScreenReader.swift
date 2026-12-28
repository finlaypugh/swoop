import Foundation
import SwoopShared

/// Reads the front app as an element list, and as a single JPEG when asked.
public actor ScreenReader: ScreenReading {
    private let system: ScreenSystem
    private let keeper: FrameKeeper
    private var stopCount = 0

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

    /// The front window as a list. Swoop's own windows are never read.
    ///
    /// `isComplete` is false when anything could not be read, was cut off or was left out on purpose. `focused` is nil
    /// when the focus could not be read.
    public func snapshot() async -> ScreenSnapshot {
        let deadline = ProcessInfo.processInfo.systemUptime + TreeLimits().maxSeconds
        let allowed = system.isAccessibilityAllowed
        var isSecureInputActive = system.isSecureInputActive
        var front = await system.frontApp()
        // Twice at most: another app may come to the front during the read, and the list must not be mixed up with it.
        for _ in 0..<2 {
            guard allowed, let app = front, app.processID != system.ownProcessID else {
                return Self.empty(front, isAvailable: allowed, isSecureInputActive: isSecureInputActive)
            }
            let system = self.system
            let contents = await Self.offActor { isCancelled in
                system.readWindow(processID: app.processID, deadline: deadline, isCancelled: isCancelled)
            }
            front = await system.frontApp()
            isSecureInputActive = isSecureInputActive || system.isSecureInputActive
            if front?.processID == app.processID {
                var snapshot = Self.empty(app, isAvailable: true, isSecureInputActive: isSecureInputActive)
                snapshot.windowTitle = contents.title
                snapshot.elements = contents.elements
                snapshot.focused = contents.focused
                snapshot.isComplete = contents.isComplete && !ImageNeed.isPageMissing(in: snapshot)
                return snapshot
            }
        }
        return Self.empty(front, isAvailable: allowed, isSecureInputActive: isSecureInputActive)
    }

    /// The front app and the secure input state only. Never complete, and nothing of the window.
    public func glance() async -> ScreenSnapshot {
        let front = await system.frontApp()
        return Self.empty(
            front, isAvailable: system.isAccessibilityAllowed, isSecureInputActive: system.isSecureInputActive)
    }

    /// A JPEG of what is on screen now, without Swoop's own windows.
    ///
    /// It is cropped to the front window when that is clearly smaller than its display. Otherwise, and when there is no
    /// front window, it shows the whole display. Either way, windows of other apps in that area are in the picture. The
    /// app's explanation of the screen recording permission must say so.
    ///
    /// Throws `ScreenReadingError`, or `CancellationError` when the task is cancelled.
    public func image() async throws -> ScreenImage {
        guard system.isScreenRecordingAllowed else { throw ScreenReadingError.screenRecordingNotAllowed }
        let stops = stopCount
        let ticket = await keeper.ticket
        // From here on, a stop makes the ticket worthless.
        guard stops == stopCount else { throw ScreenReadingError.noFrame }

        var window: ScreenRect?
        if let front = await system.frontApp(), front.processID != system.ownProcessID {
            let system = self.system
            window = await Self.offActor { _ in system.windowFrame(processID: front.processID) }
        }
        try Task.checkCancellation()
        let frame = try await keeper.frame(for: window, ticket: ticket)
        guard stops == stopCount else { throw ScreenReadingError.noFrame }
        guard let plan = Geometry.plan(
            window: window,
            display: frame.displayFrame,
            frameWidth: frame.image.width,
            frameHeight: frame.image.height
        ) else { throw ScreenReadingError.noFrame }
        return try ImageEncoder.encode(frame.image, plan: plan)
    }

    /// Ends the capture, and any request for an image in progress. Call it at the end of every task.
    public func stop() async {
        stopCount += 1
        await keeper.stop()
    }

    /// A snapshot of an app that was not read, and so never complete.
    private static func empty(_ app: FrontApp?, isAvailable: Bool, isSecureInputActive: Bool) -> ScreenSnapshot {
        ScreenSnapshot(
            app: app.map { AppInfo(bundleID: $0.bundleID, name: $0.name) },
            isAccessibilityAvailable: isAvailable,
            isSecureInputActive: isSecureInputActive,
            isComplete: false
        )
    }

    /// Runs blocking calls on another thread, so that a hung app cannot hold up `stop`.
    private static func offActor<Value: Sendable>(
        _ work: @escaping @Sendable (_ isCancelled: @escaping @Sendable () -> Bool) -> Value
    ) async -> Value {
        let flag = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: work { flag.isSet })
                }
            }
        } onCancel: {
            flag.set()
        }
    }
}

/// Which window is in front, told without reading what is in it.
public struct WindowStamp: Equatable, Sendable {
    public let bundleID: String
    public let title: String?
    public let frame: ScreenRect

    public init(bundleID: String, title: String?, frame: ScreenRect) {
        self.bundleID = bundleID
        self.title = title
        self.frame = frame
    }
}

/// A screen that can say cheaply whether the same window is still in front.
public protocol WindowStamping: ScreenReading {
    /// Nil when it cannot be told.
    func windowStamp() async -> WindowStamp?
}

extension ScreenReader: WindowStamping {
    public func windowStamp() async -> WindowStamp? {
        guard system.isAccessibilityAllowed, let front = await system.frontApp(),
              front.processID != system.ownProcessID else { return nil }
        let system = self.system
        return await Self.offActor { _ -> WindowStamp? in
            guard let frame = system.windowFrame(processID: front.processID) else { return nil }
            return WindowStamp(
                bundleID: front.bundleID, title: system.windowTitle(processID: front.processID), frame: frame)
        }
    }
}

/// Tells a blocked thread that its task was cancelled.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
