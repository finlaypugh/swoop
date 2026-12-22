import Foundation
import SwoopShared

/// Talks to the user's own `claude` program. Keeps one process per task, plus a warm spare for the next.
///
/// Always set `ModelRequest.taskSummary` after the first request of a task: it is sent only when the request goes to a
/// new process (a tier switch, or after an error), which knows nothing of the task so far.
public final class ClaudeClient: ModelClient, @unchecked Sendable {
    /// One process and what has been read from it.
    private final class Slot: @unchecked Sendable {
        let tier: ModelTier
        var parser: StreamParser
        var process: BrainProcess?
        var isDead = false

        init(tier: ModelTier) {
            self.tier = tier
            parser = StreamParser(tier: tier)
        }
    }

    private struct Turn {
        let id: UUID
        let slot: Slot
        let queue: LineQueue
    }

    private let launcher: ProcessLaunching
    /// Held for a whole public operation. Taken before `state`; never taken by process callbacks.
    private let operation = NSLock()
    /// Guards everything below, and the contents of slots.
    private let state = NSLock()
    private var current: Slot?
    private var spare: Slot?
    private var turn: Turn?
    /// The latest reply, which may hold unread lines after its turn has ended.
    private var lastQueue: LineQueue?
    private var unavailable: Set<ModelTier> = []
    private var spareTier: ModelTier = .haiku
    private var isFableAllowed = false
    private var isShutDown = false

    /// - Parameter claudePath: where the user says `claude` is, or nil to look in the usual places.
    public convenience init(claudePath: String? = nil) {
        self.init(launcher: ClaudeLauncher(userPath: claudePath))
    }

    init(launcher: ProcessLaunching) {
        self.launcher = launcher
    }

    deinit {
        retire(current)
        retire(spare)
    }

    // MARK: ModelClient

    /// Sends a request. A reply still in progress is cancelled first. Errors are `BrainError` or `CancellationError`.
    public func send(_ request: ModelRequest) -> AsyncThrowingStream<String, Error> {
        let queue = LineQueue()
        let id = UUID()
        operation.withLock {
            stopTurn()
            state.withLock { lastQueue = queue }
            do {
                try start(request, id: id, queue: queue)
            } catch {
                queue.finish(error)
            }
            warmSpare()
        }
        return queue.stream { [weak self] in self?.abandon(id, queue: queue) }
    }

    /// Stops the reply in progress, and drops any lines not yet read even if the reply was already complete.
    public func cancel() async {
        operation.withLock {
            if stopTurn() { warmSpare() }
        }
    }

    /// Forgets the current task. The next request goes to a clean process.
    public func newTask() async {
        operation.withLock {
            stopTurn()
            retire(state.withLock { current })
            warmSpare()
        }
    }

    /// Tiers not known to fail on the account.
    public func availableTiers() async -> [ModelTier] {
        state.withLock { ModelTier.allCases.filter { !unavailable.contains($0) } }
    }

    // MARK: Extras for the app

    /// Starts the warm spare. Call at launch, and with the pinned tier when the user pins one.
    /// Fable is never kept warm.
    public func prepare(tier: ModelTier = .haiku) {
        guard tier != .fable else { return }
        operation.withLock {
            let unwanted: Slot? = state.withLock {
                spareTier = tier
                return spare?.tier == tier ? nil : spare
            }
            retire(unwanted)
            warmSpare()
        }
    }

    /// Allows Fable. Call only after the user has agreed to it.
    public func allowFable() {
        state.withLock { isFableAllowed = true }
    }

    /// Stops every process. Call when the app quits.
    public func shutdown() {
        operation.withLock {
            stopTurn()
            state.withLock { isShutDown = true }
            retire(state.withLock { current })
            retire(state.withLock { spare })
        }
    }

    // MARK: Private. Callers hold `operation`.

    private func start(_ request: ModelRequest, id: UUID, queue: LineQueue) throws {
        let tier = request.tier
        try state.withLock {
            if isShutDown { throw BrainError.launchFailed }
            if tier == .fable && !isFableAllowed { throw BrainError.fableNotConfirmed }
            if unavailable.contains(tier) { throw BrainError.modelUnavailable(tier) }
        }
        let existing = state.withLock { current }
        let isContinuing = existing?.tier == tier
        let message = try PromptBuilder.message(for: request, includeSummary: !isContinuing)

        let slot: Slot
        if let existing, isContinuing {
            slot = existing
        } else {
            retire(existing)
            let warm: Slot? = state.withLock {
                guard let ready = spare, ready.tier == tier else { return nil }
                spare = nil
                return ready
            }
            slot = try warm ?? launch(tier)
        }
        let process: BrainProcess? = state.withLock {
            guard !slot.isDead else { return nil }
            current = slot
            turn = Turn(id: id, slot: slot, queue: queue)
            return slot.process
        }
        guard let process else { throw BrainError.processExited }
        process.write(message)
    }

    private func launch(_ tier: ModelTier) throws -> Slot {
        let slot = Slot(tier: tier)
        let process = try launcher.launch(
            tier: tier,
            onOutput: { [weak self] data in self?.receive(data, from: slot) },
            onExit: { [weak self] in self?.exited(slot) }
        )
        let isDead: Bool = state.withLock {
            if !slot.isDead { slot.process = process }
            return slot.isDead
        }
        if isDead { process.terminate() }
        return slot
    }

    private func warmSpare() {
        let tier: ModelTier? = state.withLock {
            isShutDown || spare != nil || unavailable.contains(spareTier) ? nil : spareTier
        }
        // If this fails, the next request tries again and reports the error.
        guard let tier, let slot = try? launch(tier) else { return }
        state.withLock {
            if !slot.isDead { spare = slot }
        }
    }

    /// Drops unread lines, and ends the turn in progress along with its process. True if a turn was in progress.
    @discardableResult
    private func stopTurn() -> Bool {
        let (stopped, unread): (Turn?, LineQueue?) = state.withLock {
            defer {
                turn = nil
                lastQueue = nil
            }
            return (turn, lastQueue)
        }
        unread?.cancel()
        guard let stopped else { return false }
        retire(stopped.slot)
        return true
    }

    private func retire(_ slot: Slot?) {
        guard let slot else { return }
        let process = state.withLock { discard(slot) }
        process?.terminate()
    }

    /// Marks a slot dead and forgets it. Callers hold `state`.
    private func discard(_ slot: Slot) -> BrainProcess? {
        slot.isDead = true
        if current === slot { current = nil }
        if spare === slot { spare = nil }
        defer { slot.process = nil } // Also breaks the reference cycle through the callbacks.
        return slot.process
    }

    /// The reader went away: drop what is left and stop the reply if it is still running.
    private func abandon(_ id: UUID, queue: LineQueue) {
        queue.cancel()
        operation.withLock {
            guard state.withLock({ turn?.id == id }) else { return }
            stopTurn()
            warmSpare()
        }
    }

    // MARK: Process callbacks. These take only `state`.

    private func receive(_ data: Data, from slot: Slot) {
        let failed: BrainProcess? = state.withLock {
            guard !slot.isDead else { return nil }
            for event in slot.parser.feed(data) {
                let queue = turn?.slot === slot ? turn?.queue : nil
                switch event {
                case .line(let line):
                    queue?.push(line)
                case .finished:
                    queue?.finish()
                    if queue != nil { turn = nil }
                case .failed(let error):
                    if case .modelUnavailable(let tier) = error { unavailable.insert(tier) }
                    queue?.finish(error)
                    if queue != nil { turn = nil }
                    return discard(slot)
                }
            }
            return nil
        }
        failed?.terminate()
    }

    private func exited(_ slot: Slot) {
        let process: BrainProcess? = state.withLock {
            guard !slot.isDead else { return nil }
            if let running = turn, running.slot === slot {
                running.queue.finish(BrainError.processExited)
                turn = nil
            }
            return discard(slot)
        }
        process?.terminate()
    }
}
