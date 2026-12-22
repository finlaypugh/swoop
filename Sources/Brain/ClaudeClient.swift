import Foundation
import SwoopShared

/// Talks to the user's own `claude` program. Keeps one process per task, plus a warm spare for the next.
///
/// Call `newTask()` before each new task, and set `ModelRequest.taskSummary` on every request after the first. The
/// summary is sent only when a request goes to a process that has not seen the task: after a tier switch, an error or a
/// cancel. Without one, such a request fails with `BrainError.missingSummary`.
///
/// Processes are started, written to and stopped on a private serial queue, so no call here waits for them except
/// `shutdown()`. Locks are never held while a reader is woken.
public final class ClaudeClient: ModelClient, @unchecked Sendable {
    /// Runs work after a delay in seconds.
    typealias Delay = @Sendable (Double, @escaping @Sendable () -> Void) -> Void

    /// Longest silence before a reply is given up, in seconds.
    static let silenceLimit = 60.0
    /// How many times to check for silence within the limit.
    static let silenceChecks = 4

    /// One process and what has been read from it. Guarded by `state`.
    private final class Slot: @unchecked Sendable {
        let tier: ModelTier
        var parser: StreamParser
        var process: BrainProcess?
        var isDead = false
        var hasExited = false
        var exitCode: Int32?
        var hasOutput = false

        init(tier: ModelTier) {
            self.tier = tier
            parser = StreamParser(tier: tier)
        }
    }

    /// One request and its reply. The variables are guarded by `state`.
    private final class Turn: @unchecked Sendable {
        let request: ModelRequest
        let isFableApproved: Bool
        let queue = LineQueue()
        var slot: Slot?
        var isDone = false
        /// True while the request may be sent again if its process turns out to be dead.
        var canRetry = false
        var quietChecks = 0

        init(request: ModelRequest, isFableApproved: Bool) {
            self.request = request
            self.isFableApproved = isFableApproved
        }
    }

    private let launcher: ProcessLaunching
    private let delay: Delay
    /// Everything that starts, writes to or stops a process runs here, in order.
    private let worker = DispatchQueue(label: "swoop.brain.client")
    /// Guards everything below. Never held while calling a process, a launcher or a `LineQueue` method that wakes a reader.
    private let state = NSLock()
    private var current: Slot?
    private var spare: Slot?
    /// The latest turn, which may be over but hold unread lines.
    private var turn: Turn?
    /// True once a line of the current task has been handed on, so a new process would lack context.
    private var isTaskUnderWay = false
    private var unavailable: Set<ModelTier> = []
    private var spareTier: ModelTier = .haiku
    private var isShutDown = false
    /// Processes asked to stop that have not reported their exit yet.
    private var stopping: [ObjectIdentifier: BrainProcess] = [:]

    /// - Parameter claudePath: where the user says `claude` is, or nil to look in the usual places.
    public convenience init(claudePath: String? = nil) {
        self.init(launcher: ClaudeLauncher(userPath: claudePath))
    }

    init(
        launcher: ProcessLaunching,
        delay: @escaping Delay = { DispatchQueue.global().asyncAfter(deadline: .now() + $0, execute: $1) }
    ) {
        self.launcher = launcher
        self.delay = delay
    }

    deinit {
        turn?.queue.cancel()
        for slot in [current, spare] {
            slot?.process?.terminate()
            slot?.process = nil
        }
    }

    // MARK: ModelClient

    /// Sends a request. A reply still in progress is cancelled first. Errors are `BrainError` or `CancellationError`.
    /// Fable needs `send(_:fableApproval:)`.
    public func send(_ request: ModelRequest) -> AsyncThrowingStream<String, Error> {
        send(request, fableApproval: nil)
    }

    /// Stops the reply in progress and drops any lines not yet read, at once. If anything was dropped, the process goes
    /// too, since it would believe those commands had run.
    public func cancel() async {
        stopReply()
    }

    /// Forgets the current task. The next request goes to a clean process.
    public func newTask() async {
        stopReply()
        worker.async {
            self.state.withLock { self.isTaskUnderWay = false }
            self.retire(self.state.withLock { self.current })
            self.warmSpare()
        }
    }

    /// Tiers not known to fail on the account.
    public func availableTiers() async -> [ModelTier] {
        state.withLock { ModelTier.allCases.filter { !unavailable.contains($0) } }
    }

    // MARK: Extras for the app

    /// Sends a request, with the user's approval of Fable from `ModelRouter.fableApproval` if there is one.
    /// A Fable request without it is refused.
    public func send(_ request: ModelRequest, fableApproval: FableApproval?) -> AsyncThrowingStream<String, Error> {
        let turn = Turn(request: request, isFableApproved: fableApproval != nil)
        let previous: Turn? = state.withLock {
            defer { self.turn = turn }
            return self.turn
        }
        let wasCut = previous?.queue.cancel() ?? false
        worker.async {
            if wasCut { self.retireProcess(of: previous) }
            self.begin(turn)
            self.warmSpare()
        }
        checkSilence(of: turn)
        let queue = turn.queue
        return queue.stream { [weak self] in
            if queue.cancel() { self?.cleanUp(after: turn) }
        }
    }

    /// Starts the warm spare. Call at launch, and with the pinned tier when the user pins one. Models hidden earlier are
    /// tried again. Fable is never kept warm.
    public func prepare(tier: ModelTier = .haiku) {
        worker.async {
            let unwanted: Slot? = self.state.withLock {
                self.unavailable = []
                guard tier != .fable else { return nil }
                self.spareTier = tier
                return self.spare?.tier == tier ? nil : self.spare
            }
            self.retire(unwanted)
            self.warmSpare()
        }
    }

    /// Stops every process and waits up to a second for them to end. Call when the app quits.
    public func shutdown() {
        state.withLock { isShutDown = true }
        stopReply()
        let processes: [BrainProcess] = worker.sync {
            retire(state.withLock { current })
            retire(state.withLock { spare })
            return state.withLock { Array(stopping.values) }
        }
        let deadline = Date(timeIntervalSinceNow: 1)
        for process in processes { process.waitForExit(seconds: max(0, deadline.timeIntervalSinceNow)) }
    }

    /// Waits until everything asked for so far has been done. For tests.
    func settle() {
        worker.sync {}
    }

    // MARK: Stopping

    private func stopReply() {
        guard let turn = state.withLock({ self.turn }), turn.queue.cancel() else { return }
        cleanUp(after: turn)
    }

    private func cleanUp(after turn: Turn) {
        worker.async {
            self.retireProcess(of: turn)
            self.warmSpare()
        }
    }

    // MARK: On `worker`

    private func retireProcess(of turn: Turn?) {
        retire(state.withLock {
            turn?.isDone = true
            return turn?.slot
        })
    }

    private func begin(_ turn: Turn) {
        guard !turn.queue.hasEnded else { return }
        do {
            try start(turn)
        } catch {
            state.withLock { turn.isDone = true }
            turn.queue.fail(error)
        }
    }

    private func start(_ turn: Turn) throws {
        let tier = turn.request.tier
        let existing: Slot? = try state.withLock {
            if isShutDown { throw BrainError.launchFailed }
            if tier == .fable && !turn.isFableApproved { throw BrainError.fableNotConfirmed }
            if unavailable.contains(tier) { throw BrainError.modelUnavailable(tier) }
            return current
        }
        if let existing, existing.tier == tier {
            let message = try PromptBuilder.message(for: turn.request, includeSummary: false)
            if attach(turn, to: existing, message: message, canRetry: true) { return }
        }

        // From here on the process is new to the task.
        let hasSummary = !(turn.request.taskSummary ?? "").isEmpty
        if state.withLock({ isTaskUnderWay }) && !hasSummary { throw BrainError.missingSummary }
        let message = try PromptBuilder.message(for: turn.request, includeSummary: true)
        retire(existing)
        let warm: Slot? = state.withLock {
            guard let ready = spare, ready.tier == tier else { return nil }
            spare = nil
            return ready
        }
        if let warm, attach(turn, to: warm, message: message, canRetry: true) { return }
        let slot = try launch(tier)
        guard attach(turn, to: slot, message: message, canRetry: false) else {
            throw BrainError.endedAtOnce(code: state.withLock { slot.exitCode })
        }
    }

    /// Gives the turn to a process and sends the message. False if the process has gone.
    private func attach(_ turn: Turn, to slot: Slot, message: Data, canRetry: Bool) -> Bool {
        let process: BrainProcess? = state.withLock {
            guard !slot.isDead else { return nil }
            current = slot
            turn.slot = slot
            turn.canRetry = canRetry
            return slot.process
        }
        process?.write(message)
        return process != nil
    }

    private func launch(_ tier: ModelTier) throws -> Slot {
        let slot = Slot(tier: tier)
        let process = try launcher.launch(
            tier: tier,
            onOutput: { [weak self] data in self?.receive(data, from: slot) },
            onExit: { [weak self] code in self?.exited(slot, code: code) }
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
        // If this fails, the next request starts a process itself and reports the error.
        guard let tier, let slot = try? launch(tier) else { return }
        state.withLock {
            if !slot.isDead { spare = slot }
        }
    }

    // MARK: On any thread

    private func retire(_ slot: Slot?) {
        guard let slot else { return }
        state.withLock { discard(slot) }?.terminate()
    }

    /// Marks a slot dead and forgets it. Returns the process to stop. Callers hold `state`.
    private func discard(_ slot: Slot) -> BrainProcess? {
        slot.isDead = true
        if current === slot { current = nil }
        if spare === slot { spare = nil }
        guard let process = slot.process else { return nil }
        slot.process = nil // Also breaks the reference cycle through the callbacks.
        if !slot.hasExited { stopping[ObjectIdentifier(slot)] = process }
        return process
    }

    private func receive(_ data: Data, from slot: Slot) {
        var lines: [String] = []
        var isFinished = false
        var failure: BrainError?
        var toStop: [BrainProcess] = []
        let reader: Turn? = state.withLock {
            guard !slot.isDead else { return nil }
            slot.hasOutput = true
            let active: Turn? = turn.flatMap { $0.slot === slot && !$0.isDone ? $0 : nil }
            active?.quietChecks = 0
            active?.canRetry = false
            for event in slot.parser.feed(data) {
                switch event {
                case .line(let line):
                    if !isFinished { lines.append(line) }
                case .finished:
                    isFinished = true
                    active?.isDone = true
                case .failed(let error):
                    failure = error
                    active?.isDone = true
                    if let process = discard(slot) { toStop.append(process) }
                    if case .modelUnavailable(let tier) = error {
                        unavailable.insert(tier)
                        if let idle = spare, idle.tier == tier, let process = discard(idle) { toStop.append(process) }
                    }
                }
            }
            if active != nil && !lines.isEmpty { isTaskUnderWay = true }
            return active
        }
        if let queue = reader?.queue {
            if let failure, !isFinished {
                queue.fail(failure)
            } else {
                for line in lines { queue.push(line) }
                if isFinished { queue.finish() }
            }
        }
        for process in toStop { process.terminate() }
    }

    private func exited(_ slot: Slot, code: Int32?) {
        var failure = BrainError.processExited(code: code)
        var retry: Turn?
        var process: BrainProcess?
        let reader: Turn? = state.withLock {
            slot.hasExited = true
            slot.exitCode = code
            stopping[ObjectIdentifier(slot)] = nil
            guard !slot.isDead else { return nil }
            process = discard(slot)
            if !slot.hasOutput { failure = .endedAtOnce(code: code) }
            guard let active = turn, active.slot === slot, !active.isDone else { return nil }
            if active.canRetry {
                active.canRetry = false
                active.slot = nil
                retry = active
                return nil
            }
            active.isDone = true
            return active
        }
        process?.terminate()
        reader?.queue.fail(failure)
        if let retry {
            worker.async {
                self.begin(retry)
                self.warmSpare()
            }
        }
    }

    /// Gives up on a reply when nothing has arrived for `silenceLimit` seconds.
    private func checkSilence(of turn: Turn) {
        delay(Self.silenceLimit / Double(Self.silenceChecks)) { [weak self, weak turn] in
            guard let self, let turn, !turn.queue.hasEnded else { return }
            let isQuiet: Bool = self.state.withLock {
                turn.quietChecks += 1
                return !turn.isDone && turn.quietChecks >= Self.silenceChecks
            }
            if isQuiet {
                turn.queue.fail(BrainError.timedOut)
                self.cleanUp(after: turn)
            } else {
                self.checkSilence(of: turn)
            }
        }
    }
}
