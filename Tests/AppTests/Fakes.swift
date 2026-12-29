import Foundation
import XCTest
import SwoopActing
import SwoopBrain
import SwoopShared
@testable import Swoop

// Everything here is made up. No test reads the screen, starts a process or sends input.

final class FakeScreen: ScreenReading, @unchecked Sendable {
    let current: ScreenSnapshot

    init(_ current: ScreenSnapshot) { self.current = current }

    func snapshot() async -> ScreenSnapshot { current }
    func image() async throws -> ScreenImage { throw CancellationError() }
    func stop() async {}
}

/// Time passes only when the test says so.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var passed = Duration.zero

    var now: ContinuousClock.Instant { lock.withLock { start.advanced(by: passed) } }
    func advance(_ duration: Duration) { lock.withLock { passed += duration } }
}

final class FakeModel: AssistantModel, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [[String]?]
    private var sent: [ModelRequest] = []
    private var warming: [ModelTier] = []
    private var open: AsyncThrowingStream<String, Error>.Continuation?

    /// A nil reply stays open until the test writes to it.
    init(_ replies: [[String]?]) { self.replies = replies }

    var requests: [ModelRequest] { lock.withLock { sent } }

    func send(_ request: ModelRequest, fableApproval: FableApproval?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            lock.withLock {
                sent.append(request)
                let reply: [String]? = replies.isEmpty ? [#"{"cmd":"done"}"#] : replies.removeFirst()
                guard let reply else {
                    open = continuation
                    return
                }
                for line in reply { continuation.yield(line) }
                continuation.finish()
            }
        }
    }

    /// Writes to the open reply and ends it.
    func finishOpenReply(_ lines: [String]) {
        let continuation = lock.withLock { open }
        for line in lines { continuation?.yield(line) }
        continuation?.finish()
    }

    func newTask() async {}
    func cancel() async {}
    func availableTiers() async -> [ModelTier] { ModelTier.allCases }
    func prepare(tier: ModelTier) {}
    func warm(tier: ModelTier) { lock.withLock { warming.append(tier) } }
    var warmed: [ModelTier] { lock.withLock { warming } }
}

final class FakeHands: AssistantHands, ActionSession, @unchecked Sendable {
    private let gate = StopGate()
    private let lock = NSLock()
    private var done: [ResolvedAction] = []
    /// Why nothing may act now.
    private var closed: ActingError?

    /// App names that no app is found for. Set before the hands are used.
    var unknownApps: Set<String> = []
    var performed: [ResolvedAction] { lock.withLock { done } }
    var mark: StopGate.Mark { gate.mark }

    func begin(since mark: StopGate.Mark) throws -> any ActionSession {
        guard mark == gate.mark else { throw ActingError.stopped }
        lock.withLock { closed = nil }
        return self
    }

    func stop() {
        gate.stop()
        lock.withLock { closed = .stopped }
    }
    func pause() {
        _ = gate.pause()
        lock.withLock { closed = .paused }
    }
    func setPracticeMode(_ on: Bool) {}

    func perform(_ action: ResolvedAction, checkedIn app: AppInfo?) async throws {
        if let closed = lock.withLock({ closed }) { throw closed }
        if case .openApp(let name) = action, unknownApps.contains(name) { throw ActingError.appNotFound(name) }
        lock.withLock { done.append(action) }
    }
}

final class FakeMonitor: InterruptMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (UserInterrupt) -> Void)?
    var fails = false

    func start(handler: @escaping @Sendable (UserInterrupt) -> Void) throws {
        if fails { throw InterruptMonitorError.notTrusted }
        lock.withLock { self.handler = handler }
    }

    func stop() {}

    func send(_ interrupt: UserInterrupt) {
        lock.withLock { handler }?(interrupt)
    }
}

@MainActor
final class FakePresenter: AssistantPresenting {
    private(set) var statuses: [AssistantStatus] = []
    private(set) var markers: [ScreenPoint] = []

    var last: AssistantStatus? { statuses.last }
    var question: ConfirmationRequest? {
        if case .awaitingConfirmation(let request)? = last { return request }
        return nil
    }

    func show(status: AssistantStatus) { statuses.append(status) }
    func showModel(_ tier: ModelTier) {}
    func showAvailableModels(_ tiers: [ModelTier]) {}
    func showMarker(at point: ScreenPoint, label: String) { markers.append(point) }
    func hideMarker() {}
}

@MainActor
struct Harness {
    let presenter = FakePresenter()
    let model: FakeModel
    let hands = FakeHands()
    let monitor = FakeMonitor()
    let coordinator: TaskCoordinator

    init(
        _ replies: [[String]?] = [], labels: [String] = ["Play"],
        waitForPause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        installed: Set<String> = ["Chrome", "Spotify", "Missing"],
        settle: @escaping @Sendable () async -> Void = {},
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        screen: (any ScreenReading)? = nil,
        pointer: @escaping () -> ScreenPoint? = { nil },
        presenter shown: (any AssistantPresenting)? = nil
    ) {
        let model = FakeModel(replies)
        let elements = labels.enumerated().map { index, label in
            UIElement(
                id: index + 1, role: "AXButton", label: label,
                frame: ScreenRect(x: 100, y: Double(100 + index * 40), width: 80, height: 20), isSecure: false)
        }
        let snapshot = ScreenSnapshot(
            app: AppInfo(bundleID: "com.apple.mail", name: "Mail"), windowTitle: "Example", elements: elements,
            isAccessibilityAvailable: true, isSecureInputActive: false, isComplete: true)
        self.model = model
        coordinator = TaskCoordinator(
            presenter: shown ?? presenter, screen: screen ?? FakeScreen(snapshot), model: model, hands: hands, monitor: monitor,
            holdKeyModifiers: [.control, .shift], settle: settle, waitForPause: waitForPause,
            isInstalled: { installed.contains($0) }, now: now, pointer: pointer)
    }

    /// Waits, for a few seconds at most, until something is true.
    func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("waited too long", file: file, line: line)
    }

    func run(_ text: String) async {
        coordinator.submit(text)
        await until { !coordinator.isRunning }
    }
}
