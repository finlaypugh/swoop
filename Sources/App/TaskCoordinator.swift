import Foundation
import SwoopActing
import SwoopBrain
import SwoopCore
import SwoopInterface
import SwoopSeeing
import SwoopShared

/// The task loop: takes the user's request, looks, asks the model, has every command checked, and acts.
///
/// Rules it keeps:
/// - Every action goes through the task's one `StepGate`, judged on a snapshot taken just before. Only `.run` is run.
/// - `ModelRequest.text` holds the user's words or fixed words of Swoop's, never anything from the screen.
/// - Nothing runs while a question is open or the task is paused.
/// - In practice mode nothing is handed to the mouse and keyboard at all.
/// - After any await, a task that was stopped or replaced does nothing more.
/// - While the user is still speaking, only apps and the fixed websites are opened or brought up, through the same
///   gate.
@MainActor
final class TaskCoordinator: AssistantControlling {
    /// Most requests to the model in one task.
    static let maxRounds = 20
    /// Failed attempts in a row after which the task is given up. The model is changed after two.
    static let maxFailures = 4

    static let performedText = "The commands were carried out. Here is the screen now. Send done if the task is finished."
    static let lookText = "Here is the screen now."
    static let practiceText = "Practice mode: nothing is really done. Carry on as if the step worked, or send done."
    static let refusedText = "Swoop did not carry out the last command, because it is not allowed or the screen changed."
    static let talkKeyReason = "Swoop never presses its own talk key."
    static let noPictureText = " No picture of the screen is available, because Screen Recording is not allowed."
    static let noPictureNote = "Swoop could not take a picture of the screen. Allow Screen Recording for Swoop in "
        + "System Settings, Privacy & Security."
    static let talkingText = "Paused while you talk. Say stop, continue or a new request."
    static let amendedNote = " (Note from Swoop: this changes the task under way. Carry on with it, changed as said. "
        + "Do not repeat what was already done.)"
    static let brokenText = "The last reply could not be read. Reply only with command lines. Here is the screen now."
    static let failedText = "The last step failed, and part of it may have been done. Look before going on."
    static let resumedText = "The user used the mouse or keyboard, so the task paused, and has now resumed. "
        + "Part of the last step may not have been done. Look before going on."

    /// One task.
    final class Run {
        /// What is still to be done.
        var request: String
        /// The user's own words for this task as said: the request, then each change to it.
        var words: [String]
        /// The user's own words from shortly before this task.
        var earlier: [String] = []
        /// The words change a task that was under way, so they mean nothing to the rules that need no model.
        var isAmendment: Bool { words.count > 1 }
        /// Swoop's note to the model about what was done while the user was speaking.
        var note = ""
        var early: Listening?
        /// Taken when the user asked.
        var mark: StopGate.Mark?
        let gate: StepGate
        var practice: Bool
        var session: (any ActionSession)?
        var steps: [TaskStep] = []
        var practised: [String] = []
        var said: String?
        var rounds = 0
        var failures = 0
        /// Commands refused since the last one that was carried out.
        var refusals = 0
        /// A picture was wanted and Screen Recording is not allowed.
        var lacksPicture = false
        var wantsImage = false
        var isPaused = false
        var pauses = 0
        var resumeMark: StopGate.Mark?
        /// The question on screen, and its answer.
        var question: UUID?
        var answer = false
        /// The loop, waiting for an answer or for Resume. False when the task is over.
        var waiter: CheckedContinuation<Bool, Never>?
        /// The commands this one is part of, when the user keeps talking. Nil for a task of its own.
        var batch: Batch?
        /// The loop, waiting until the user has finished talking. False when the task is over.
        var quietWaiter: CheckedContinuation<Bool, Never>?
        var pauseReason = ""
        var watch = Stopwatch()

        init(request: String, practice: Bool, gate: StepGate) {
            self.gate = gate
            self.request = request
            words = [request]
            self.practice = practice
        }
    }

    /// How a step or a reply ended.
    private enum Outcome {
        /// The next command of the reply may run.
        case carryOn
        /// Drop the rest of the reply and ask again, with these words.
        case again(String)
        /// An attempt failed. Ask again, or give up.
        case failure(String, String)
        /// The task is over, or a newer one has taken its place.
        case over
    }

    /// How an action that needs no model ended.
    private enum Simple {
        case done
        /// Nothing was opened, and the model may find another way.
        case forTheModel
        /// The task is over.
        case over
    }

    weak var presenter: (any AssistantPresenting)?
    let screen: any ScreenReading
    let model: any AssistantModel
    let hands: any AssistantHands
    private let monitor: any InterruptMonitoring
    private let holdKeyModifiers: Set<KeyModifier>
    let asksLess: Bool
    private let settle: @Sendable () async -> Void
    private let settleAfterAction: @Sendable () async -> Void
    let waitForPause: @Sendable (Duration) async throws -> Void
    let isInstalled: @Sendable (String) async -> Bool
    let now: @Sendable () -> ContinuousClock.Instant
    private let pointer: () -> ScreenPoint?
    /// Called on double Escape, and when it can no longer be seen, whether or not a task is running.
    var onEmergencyStop: (() -> Void)?

    /// How long the parts of the last task took.
    private(set) var lastTimings: TaskTimings?
    /// When the talk key was last let go of.
    var releasedAt: ContinuousClock.Instant?
    var recent = RecentRequests()

    var listening: Listening?
    /// A recording whose text was left for the user to check, so that sending it opens nothing twice.
    var unsent: (text: String, listening: Listening, until: ContinuousClock.Instant)?
    var router = ModelRouter()
    var isPracticeMode = false
    private(set) var isMonitoring = false
    var current: Run?
    /// The commands of a user who keeps talking. Always nil while that is switched off.
    var batch: Batch?
    /// Whether Speech starts its text again after a pause, as learned from earlier recordings.
    var speechStartsAgain: Bool?
    /// The microphone and the list of commands, while the user keeps talking.
    weak var talk: (any TalkControlling)?
    /// Whether the user clicked, scrolled or pressed a key outside Swoop within this time. Yes when in doubt.
    var hasFirmInput: (Duration) -> Bool = { _ in true }
    /// Told when the talk key goes down before anything watches the keyboard.
    var talkKeyWentDown: () -> Void = {}
    /// Whether the talk key's modifiers are up. A click or key sent before that would mean something else.
    var isTalkKeyUp: () -> Bool = { true }
    var cleanup: Task<Void, Never>?
    /// The latest task's work, so that tests can wait for it.
    private(set) var work: Task<Void, Never>?

    init(
        presenter: any AssistantPresenting,
        screen: any ScreenReading,
        model: any AssistantModel,
        hands: any AssistantHands,
        monitor: any InterruptMonitoring,
        holdKeyModifiers: Set<KeyModifier>,
        asksLess: Bool = false,
        settle: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(300)) },
        waitForPause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        isInstalled: @escaping @Sendable (String) async -> Bool = { _ in false },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        settleAfterAction: (@Sendable () async -> Void)? = nil,
        pointer: @escaping () -> ScreenPoint? = { nil }
    ) {
        self.presenter = presenter
        self.screen = screen
        self.model = model
        self.hands = hands
        self.monitor = monitor
        self.holdKeyModifiers = holdKeyModifiers
        self.asksLess = asksLess
        self.settle = settle
        self.settleAfterAction = settleAfterAction ?? settle
        self.waitForPause = waitForPause
        self.isInstalled = isInstalled
        self.now = now
        self.pointer = pointer
    }

    var isRunning: Bool { current != nil }

    // MARK: From the user

    func submit(_ text: String) {
        if let batch {
            add(text, to: batch)
            return
        }
        if let old = current {
            // A card on screen is never answered or changed by words.
            if old.isPaused, old.question == nil, listening == nil, Correction.isOne(text) {
                amend(old, with: text)
                return
            }
            end(old, with: .idle)
        }
        var early = listening
        let isFromRecording = early != nil
        listening = nil
        early?.stopTimer()
        if early == nil, let kept = unsent, kept.text == text, now() < kept.until { early = kept.listening }
        unsent = nil
        if early?.isStopped == true, isFromRecording {
            if let early { dropLook(early) }
            hands.stop()
            presenter?.show(status: .finished("Stopped."))
            return
        }
        // Taken now, so that a stop from here on keeps the task from ever acting.
        let mark = (isFromRecording ? early?.mark : nil) ?? hands.mark
        if let problem = startMonitoring() {
            if let early { dropLook(early) }
            presenter?.show(status: .failed(problem))
            return
        }
        let run = Run(
            request: text, practice: isPracticeMode, gate: early?.gate ?? StepGate(asksLess: asksLess))
        run.early = early
        run.mark = mark
        run.earlier = recent.words(at: now())
        remember(text)
        run.watch = Stopwatch(releasedAt: releasedAt, textAt: now())
        releasedAt = nil
        // An early open may still be under way, and beginning now would cut it off.
        if early?.chain == nil {
            do {
                run.session = try hands.begin(since: mark)
            } catch {
                if let early { dropLook(early) }
                presenter?.show(status: .failed(Self.message(error)))
                return
            }
        }
        start(run)
    }

    /// Carries a task on with a change the user asked for: the same gate, so the same steps count, and whatever of the
    /// last reply had not run is dropped.
    private func amend(_ old: Run, with text: String) {
        end(old, with: .idle)
        let mark = hands.mark
        if let problem = startMonitoring() {
            presenter?.show(status: .failed(problem))
            return
        }
        let run = amended(old, with: text)
        run.mark = mark
        do {
            run.session = try hands.begin(since: mark)
        } catch {
            presenter?.show(status: .failed(Self.message(error)))
            return
        }
        start(run)
    }

    /// The task as it goes on with a change. It has no mark and may not act yet.
    func amended(_ old: Run, with text: String) -> Run {
        let run = Run(request: text, practice: old.practice || isPracticeMode, gate: old.gate)
        run.words = old.words + [text]
        run.earlier = old.earlier
        run.note = Self.amendedNote
        run.steps = old.steps
        run.practised = old.practised
        run.rounds = old.rounds
        run.lacksPicture = old.lacksPicture
        run.watch = Stopwatch(releasedAt: releasedAt, textAt: now())
        releasedAt = nil
        remember(text)
        return run
    }

    /// Keeps a request for follow-ups. Text to be typed is not kept: it may be private.
    func remember(_ text: String) {
        if case .type? = InstantCommands.action(for: text) { return }
        recent.add(text, at: now())
    }

    func start(_ run: Run) {
        current = run
        presenter?.show(status: .thinking)
        let earlier = cleanup
        work = Task { [weak self] in
            await earlier?.value
            await self?.perform(run)
        }
    }

    /// The things to open when the request is nothing but those and every app among them is installed.
    private func openChain(_ request: String) async -> [SpokenOpen]? {
        guard let opens = OpenChain.read(request) else { return nil }
        for open in opens {
            guard case .openApp(let name) = open.action else { continue }
            guard await isInstalled(name) else { return nil }
        }
        return opens
    }

    func confirm(_ id: UUID, approved: Bool) {
        guard let run = current, run.question == id, let waiter = run.waiter else {
            if current == nil { presenter?.show(status: .idle) }
            return
        }
        run.question = nil
        run.answer = approved
        run.waiter = nil
        presenter?.show(status: .thinking)
        waiter.resume(returning: true)
    }

    func stop() {
        listening?.isStopped = true
        listening?.isBlocked = true
        listening?.stopTimer()
        if let run = current {
            end(run, with: .finished("Stopped."))
        } else if let batch {
            hands.stop()
            finish(batch, with: .finished("Stopped."))
        } else {
            hands.stop()
            presenter?.show(status: .idle)
        }
    }

    func talkOver() {
        if current == nil, let batch, batch.hasWaiting {
            hands.pause()
            hold(batch, Self.talkingText)
            return
        }
        guard let run = current, run.question == nil else { return }
        // Before anything else: what is under way must send nothing more while the talk key's modifiers are down.
        hands.pause()
        pause(run, Self.talkingText)
    }

    func resume() {
        guard let run = current, run.isPaused, let mark = run.resumeMark else {
            if current == nil, let batch, batch.hold != nil {
                release(batch)
                return
            }
            if current == nil { presenter?.show(status: .idle) }
            return
        }
        do {
            run.session = try hands.begin(since: mark)
        } catch {
            end(run, with: .failed(Self.message(error)))
            return
        }
        run.isPaused = false
        run.batch?.forgetHold()
        presenter?.show(status: .thinking)
        let waiter = run.waiter
        run.waiter = nil
        waiter?.resume(returning: true)
    }

    func setModelChoice(_ choice: ModelChoice) {
        router.setChoice(choice)
        if case .fixed(let tier) = choice { model.prepare(tier: tier) }
    }

    func setPracticeMode(_ on: Bool) {
        isPracticeMode = on
        // A task that was ever practised stays practised: its earlier steps never happened.
        if on {
            current?.practice = true
            batch?.practice = true
        }
        hands.setPracticeMode(on)
    }

    // MARK: Interrupts

    func interrupted(_ interrupt: UserInterrupt) {
        if interrupt == .monitoringLost { isMonitoring = false }
        // Last, so that the recording is marked as stopped before it is thrown away.
        defer { if interrupt != .userInput { onEmergencyStop?() } }
        if let listening, current == nil {
            listening.isBlocked = true
            listening.stopTimer()
            if interrupt == .userInput {
                listening.isInterrupted = true
            } else {
                listening.isStopped = true
                hands.stop()
                presenter?.show(status: .finished("Stopped."))
            }
        }
        guard let run = current else {
            if let batch { interrupted(batch, interrupt) }
            return
        }
        switch interrupt {
        case .stop:
            end(run, with: .finished("Stopped."))
        case .monitoringLost:
            end(run, with: .failed("Swoop can no longer see double Escape, so it stopped."))
        case .userInput:
            // Moving to the question's buttons is how it gets answered, and nothing runs meanwhile.
            guard run.question == nil else { return }
            if let batch = run.batch {
                // The next command may just have opened the gate again.
                hands.pause()
                batch.touched(at: now())
            }
            pause(run)
        }
    }

    func startMonitoring() -> String? {
        if isMonitoring { return nil }
        do {
            try monitor.start { [weak self] interrupt in
                let owner = self
                Task { @MainActor in owner?.interrupted(interrupt) }
            }
        } catch {
            return Self.message(error)
        }
        isMonitoring = true
        return nil
    }

    func pause(_ run: Run, _ reason: String = "Paused because you used the mouse or keyboard.") {
        guard !run.isPaused else { return }
        run.isPaused = true
        run.pauses += 1
        run.resumeMark = hands.mark
        run.session = nil
        run.pauseReason = reason
        presenter?.show(status: .paused(reason))
        if let batch = run.batch { showCommands(batch) }
    }

    // MARK: Ending

    /// Ends the task, and everything that was to follow it.
    func end(_ run: Run, with status: AssistantStatus) {
        guard current === run else { return }
        detach(run, stopsHands: true)
        let shown = Self.outcome(of: run, status)
        if let batch = run.batch {
            finish(batch, with: shown)
        } else {
            presenter?.show(status: shown)
        }
    }

    /// Ends this task alone: it is done, it failed, or the user said no. What was to follow it may still run.
    /// `isDone` is false when the user said no.
    func close(_ run: Run, with status: AssistantStatus, isDone: Bool = true) {
        guard let batch = run.batch else {
            end(run, with: status)
            return
        }
        guard current === run else { return }
        batch.session = run.session
        detach(run, stopsHands: false)
        closed(run, batch, with: Self.outcome(of: run, status), isDone: isDone)
    }

    /// Takes a task away from the loop, which then does nothing more. `stopsHands` also ends everything that was allowed
    /// to act since the user asked.
    func detach(_ run: Run, stopsHands: Bool) {
        current = nil
        lastTimings = run.watch.timings
        run.session = nil
        if stopsHands { hands.stop() }
        work?.cancel()
        let waiter = run.waiter
        run.waiter = nil
        waiter?.resume(returning: false)
        let quietWaiter = run.quietWaiter
        run.quietWaiter = nil
        quietWaiter?.resume(returning: false)
        let model = self.model
        let screen = self.screen
        // Waited for, so that nothing can start the capture again after the stop.
        let looking = cancelLook(run.early)
        cleanup = Task {
            await model.cancel()
            await looking.value
            await screen.stop()
        }
        presenter?.hideMarker()
    }

    /// How a task ended, with what the user should know about missing pictures.
    static func outcome(of run: Run, _ status: AssistantStatus) -> AssistantStatus {
        guard run.lacksPicture else { return status }
        switch status {
        case .finished(let text): return .finished("\(text) \(noPictureNote)")
        case .failed(let text): return .failed("\(text) \(noPictureNote)")
        case .idle, .listening, .thinking, .acting, .awaitingConfirmation, .paused: return status
        }
    }

    private func finish(_ run: Run, _ text: String) {
        var result = text
        if !run.practised.isEmpty {
            result = "Practice mode, nothing was sent. Would: \(run.practised.joined(separator: "; ")). \(text)"
        }
        close(run, with: .finished(result))
    }

    func isAlive(_ run: Run) -> Bool { current === run }

    private func show(_ status: AssistantStatus, for run: Run) {
        if isAlive(run), !run.isPaused { presenter?.show(status: status) }
    }

    // MARK: The loop

    private func perform(_ run: Run) async {
        guard isAlive(run) else { return }
        if let chain = run.early?.chain {
            await chain.value
            guard isAlive(run) else { return }
        }
        if !run.isAmendment, await performWithoutModel(run) { return }
        guard isAlive(run) else { return }
        await model.newTask()
        guard isAlive(run) else { return }

        // A change to a task that has asked a model keeps its model, unless the change names one.
        let route = run.isAmendment && run.rounds > 0 ? router.amendTask(run.request) : router.startTask(run.request)
        if case .choiceChanged(let choice) = route.decision {
            finish(run, "The model is now \(Self.name(choice)).")
            return
        }
        var text = route.text + run.note
        while isAlive(run) {
            let pauses = run.pauses
            if run.isPaused {
                guard await wait(run) else { return }
                text = Self.resumedText
                continue
            }
            guard run.rounds < Self.maxRounds else {
                close(run, with: .failed("This task took too many tries, so Swoop stopped."))
                return
            }
            guard let tier = await tier(for: run) else { return }
            run.rounds += 1
            var outcome = await round(run, text: text, tier: tier)
            guard isAlive(run) else { return }
            if run.isPaused || run.pauses != pauses { outcome = .again(Self.resumedText) }
            switch outcome {
            case .carryOn:
                text = run.practice ? Self.practiceText : Self.performedText
            case .again(let words):
                text = words
            case .failure(let words, let message):
                run.failures += 1
                guard run.failures < Self.maxFailures else {
                    close(run, with: .failed(message))
                    return
                }
                _ = router.recordFailure()
                run.wantsImage = true
                text = words
            case .over:
                return
            }
        }
    }

    /// Does what needs no model: what is left of a chain of opens, or one simple action. True when that is the end of it.
    private func performWithoutModel(_ run: Run) async -> Bool {
        // After an app that never came to the front, the model has to look before the rest is done.
        let isOutOfFront = run.early?.isOutOfFront == true
        var chain: [SpokenOpen]?
        if !isOutOfFront {
            chain = await openChain(run.request)
            guard isAlive(run) else { return true }
        }
        if let opens = chain {
            let done = openedEarly(run)
            record(done, run)
            // Each early open accounts for one name only: "Notes" and "Sticky Notes" are two apps.
            var left = opens
            for early in done {
                let exact = left.firstIndex { $0.name.lowercased() == early.name.lowercased() }
                if let index = exact ?? left.firstIndex(where: { $0.isSame(as: early) }) { left.remove(at: index) }
            }
            chain = left
            if left.isEmpty {
                finish(run, "Done.")
                return true
            }
        } else if !leaveOutEarly(run) {
            finish(run, "Done.")
            return true
        }
        if run.session == nil, !run.isPaused, let mark = run.mark {
            do {
                run.session = try hands.begin(since: mark)
            } catch {
                end(run, with: .failed(Self.message(error)))
                return true
            }
        }
        if let chain {
            return await openEach(chain, run)
        }
        if !isOutOfFront, let action = await instantAction(run.request) {
            return await instant(action, run)
        }
        return false
    }

    /// The tier for the next request, asking about Fable first if need be. Nil when the task is over.
    private func tier(for run: Run) async -> ModelTier? {
        var decision = router.decide()
        while true {
            switch decision {
            case .use(let tier):
                presenter?.showModel(tier)
                return tier
            case .confirmFable:
                let request = ConfirmationRequest(
                    title: "Use Fable?", detail: "Fable may cost extra on your account.", confirmLabel: "Use Fable")
                // Asked only once the user has finished talking, and not while the task is paused.
                while run.batch?.isQuiet == false || (run.batch != nil && run.isPaused) {
                    if await waitUntilQuiet(run, "Will ask: \(request.title)") == .over { return nil }
                    if run.isPaused {
                        guard await wait(run) else { return nil }
                    }
                }
                guard let approved = await ask(request, run) else { return nil }
                decision = router.answerFable(approved: approved)
            case .choiceChanged, .noneAvailable:
                end(run, with: .failed("No model is available on this account."))
                return nil
            }
        }
    }

    /// Waits for the answer to a question. Nil when the task is over.
    ///
    /// Moving to the card's buttons closes the gate, so an answer opens it again. A stop since the card appeared keeps
    /// it closed.
    private func ask(_ request: ConfirmationRequest, _ run: Run) async -> Bool? {
        guard isAlive(run) else { return nil }
        run.question = request.id
        let mark = hands.mark
        let isOpen = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            run.waiter = continuation
            presenter?.show(status: .awaitingConfirmation(request))
        }
        guard isOpen, isAlive(run) else { return nil }
        do {
            run.session = try hands.begin(since: mark)
        } catch {
            end(run, with: .failed(Self.message(error)))
            return nil
        }
        return run.answer
    }

    /// Waits for Resume. False when the task is over.
    private func wait(_ run: Run) async -> Bool {
        guard isAlive(run) else { return false }
        let isOpen = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            run.waiter = continuation
        }
        return isOpen && isAlive(run)
    }

    /// One request and its reply.
    private func round(_ run: Run, text: String, tier: ModelTier) async -> Outcome {
        show(.thinking, for: run)
        let seen: ScreenSnapshot
        if let prepared = await preparedSnapshot(for: run) {
            seen = prepared
        } else {
            guard isAlive(run) else { return .over }
            seen = await screen.snapshot()
        }
        guard isAlive(run) else { return .over }
        var image: ScreenImage?
        var isPictureRefused = false
        if run.wantsImage || ImageNeed.isNeeded(for: seen) {
            // Without a picture the element list has to do.
            do {
                image = try await screen.image()
            } catch ScreenReadingError.screenRecordingNotAllowed {
                isPictureRefused = true
            } catch {}
            guard isAlive(run) else { return .over }
        }
        run.wantsImage = false
        if isPictureRefused, !run.lacksPicture {
            run.lacksPicture = true
            presenter?.showEarly(Self.noPictureNote)
        }
        let request = ModelRequest(
            text: isPictureRefused ? text + Self.noPictureText : text, snapshot: seen, image: image, tier: tier,
            taskSummary: Self.summary(for: run))

        run.gate.beginReply()
        var reader = ReplyReader()
        var commands = 0
        let pauses = run.pauses
        do {
            for try await line in model.send(request, fableApproval: router.fableApproval) {
                guard isAlive(run) else { return .over }
                if run.isPaused || run.pauses != pauses { return .again(Self.resumedText) }
                switch reader.read(line) {
                case .blank:
                    continue
                case .broken:
                    return .failure(Self.brokenText, "The model's replies could not be read.")
                case .afterEnd:
                    return .carryOn
                case .command(let command):
                    run.watch.command(at: now())
                    commands += 1
                    let outcome = await handle(command, seen: seen, image: image, run)
                    guard case .carryOn = outcome else { return outcome }
                }
            }
        } catch BrainError.modelUnavailable(let missing) {
            guard isAlive(run) else { return .over }
            _ = router.markUnavailable(missing)
            let tiers = await model.availableTiers()
            guard isAlive(run) else { return .over }
            presenter?.showAvailableModels(tiers)
            return .again(text)
        } catch let error as BrainError {
            guard isAlive(run) else { return .over }
            guard Self.mayRetry(error) else {
                end(run, with: .failed(Self.message(error)))
                return .over
            }
            return .failure(Self.failedText, Self.message(error))
        } catch {
            guard isAlive(run) else { return .over }
            return .failure(Self.failedText, Self.message(error))
        }
        // A cancelled stream ends without an error.
        guard isAlive(run), !Task.isCancelled else { return .over }
        if run.isPaused || run.pauses != pauses { return .again(Self.resumedText) }
        if commands == 0 { return .failure(Self.brokenText, "The model gave an empty reply.") }
        router.recordSuccess()
        run.failures = 0
        // A reply that only talks is the answer.
        if let said = run.said {
            finish(run, said)
            return .over
        }
        return .carryOn
    }

    /// What a new process is told. Only the user's own words and fixed kinds of step, nothing from the screen or from
    /// the model.
    private static func summary(for run: Run) -> String? {
        guard run.rounds > 1 || !run.steps.isEmpty || !run.earlier.isEmpty || run.isAmendment else { return nil }
        // Every change is named: a later round, or a new process, is told of them nowhere else.
        let request = run.isAmendment ? run.words.joined(separator: "; then changed to: ") : run.request + run.note
        return TaskSummary.make(request: request, steps: run.steps, earlier: run.earlier)
    }

    private func handle(
        _ command: ModelCommand, seen: ScreenSnapshot, image: ScreenImage?, _ run: Run
    ) async -> Outcome {
        if case .action(.key(let stroke), _) = command, isHoldKey(stroke) {
            return refused(Self.talkKeyReason, run)
        }
        if case .action(let action, _) = command, !Self.isOnlyOpening(action) {
            switch await waitForKeyUp(run) {
            case .goOn: break
            case .paused: return .again(Self.resumedText)
            case .over: return .over
            }
        }
        let pauses = run.pauses
        // Only an action is judged on the screen as it is now; the gate reads nothing of it for the other commands.
        let now: ScreenSnapshot
        if case .action(let action, _) = command {
            now = await look(for: action)
        } else {
            now = seen
        }
        guard isAlive(run) else { return .over }
        if run.isPaused || run.pauses != pauses { return .again(Self.resumedText) }

        switch run.gate.check(command, seen: seen, image: image, now: now) {
        case .run(let resolved):
            guard case .action(let action, _) = command else { return .over }
            // The answer came before the action did, so an earlier "say" is not the last word.
            run.said = nil
            return await act(action, resolved, now: now, run)
        case .needsConfirmation(let request, let marker):
            guard case .action(let action, _) = command else { return .over }
            run.said = nil
            if run.practice {
                run.practised.append("ask before: \(request.title)")
                return .carryOn
            }
            if run.batch?.isQuiet == false {
                // The question comes once the user has finished talking, and about the screen as it is then.
                switch await waitUntilQuiet(run, "Will ask: \(request.title)") {
                case .goOn: return await handle(command, seen: seen, image: image, run)
                case .paused: return .again(Self.resumedText)
                case .over: return .over
                }
            }
            return await confirmThenAct(action, request, marker, run)
        case .refused(let reason):
            return refused(reason, run)
        case .budgetExhausted:
            end(run, with: .failed("This task reached its limit of \(TaskLimits.maxSteps) steps."))
            return .over
        case .notAnAction(let command):
            switch command {
            case .say(let words):
                run.said = words
                show(.acting(words), for: run)
                return .carryOn
            case .done(let words):
                router.recordSuccess()
                finish(run, words ?? run.said ?? "Done.")
                return .over
            case .look:
                run.wantsImage = true
                run.steps.append(.looked)
                return .again(Self.lookText)
            case .escalate:
                _ = router.escalate()
                return .again(Self.lookText)
            case .action:
                return .over
            }
        }
    }

    private func confirmThenAct(
        _ action: Action, _ request: ConfirmationRequest, _ marker: StepMarker?, _ run: Run, settles: Bool = true
    ) async -> Outcome {
        if let marker { presenter?.showMarker(at: marker.point, label: marker.label) }
        guard let approved = await ask(request, run) else { return .over }
        presenter?.hideMarker()
        guard approved else {
            close(run, with: .finished("You said no, so Swoop did not do that."), isDone: false)
            return .over
        }
        // Time for the app behind the card to have the keyboard again.
        await settle()
        let now = await screen.snapshot()
        guard isAlive(run) else { return .over }
        if run.isPaused { return .again(Self.resumedText) }
        switch run.gate.confirm(request.id, approved: true, now: now) {
        case .run(let resolved):
            return await act(action, resolved, now: now, run, settles: settles)
        case .refused(let reason):
            return refused(reason, run)
        case .needsConfirmation, .budgetExhausted, .notAnAction:
            return refused("Swoop could not do that.", run)
        }
    }

    /// Tells the model why, in the gate's own fixed words, never text from the screen. Refused again and again, it
    /// counts as a failed attempt.
    private func refused(_ reason: String, _ run: Run) -> Outcome {
        run.steps.append(.failed)
        run.refusals += 1
        let words = "\(Self.refusedText) \(reason)"
        return run.refusals > 1 ? .failure(words, reason) : .again(words)
    }

    /// Opening and waiting depend on nothing in the window, so it is not read for them.
    private func look(for action: Action) async -> ScreenSnapshot {
        switch action {
        case .openApp, .openSite, .wait: return await screen.glance()
        case .click, .type, .key, .scroll, .quitApp: return await screen.snapshot()
        }
    }

    /// `settles` gives the screen time to change before it is read again.
    private func act(
        _ action: Action, _ resolved: ResolvedAction, now: ScreenSnapshot, _ run: Run, settles: Bool = true
    ) async -> Outcome {
        // The last look before anything is sent: the talk key may have gone down again since it was asked for.
        if !Self.isOnlyOpening(action), let batch = run.batch, batch.source == .key, !batch.isQuiet {
            return .again(Self.resumedText)
        }
        let point: ScreenPoint?
        switch resolved {
        case .click(let place, _, _): point = place
        // Showing the marker moves the command bar out of the way. The pointer is often on the bar, after a click on
        // the microphone or Go, and a scroll there would be refused.
        case .scroll(_, _, let place): point = place ?? pointer()
        case .type, .key, .openApp, .quitApp, .openSite, .wait: point = nil
        }
        let title = ActionDescriber.describe(action, snapshot: now, point: point)
        show(.acting(run.practice ? "Practice: \(title)" : title), for: run)
        if let point { presenter?.showMarker(at: point, label: title) }
        defer { if point != nil { presenter?.hideMarker() } }

        if run.practice {
            run.watch.action(at: self.now())
            run.practised.append(title)
            run.steps.append(TaskStep(action))
            run.refusals = 0
            return .carryOn
        }
        let pauses = run.pauses
        do {
            guard let session = run.session else { throw ActingError.superseded }
            try await session.perform(resolved, checkedIn: now.app)
        } catch {
            guard isAlive(run) else { return .over }
            run.steps.append(.failed)
            if run.pauses != pauses { return .again(Self.resumedText) }
            switch error as? ActingError {
            case .paused?:
                pause(run)
                return .again(Self.resumedText)
            case .stopped?:
                end(run, with: .finished("Stopped."))
                return .over
            case .practiceModeChanged?, .superseded?, .notMonitoring?, .secureInputActive?, .inputNotAllowed?:
                end(run, with: .failed(Self.message(error)))
                return .over
            default:
                return .failure(Self.failedText, Self.message(error))
            }
        }
        guard isAlive(run) else { return .over }
        run.watch.action(at: self.now())
        run.steps.append(TaskStep(action))
        run.refusals = 0
        if settles { await settleAfterAction() }
        return isAlive(run) ? .carryOn : .over
    }

    // MARK: Without a model

    /// The request as one action that needs no model, if it is one. "go to" and the like reach the model unless they
    /// name an installed app or a website.
    private func instantAction(_ request: String) async -> Action? {
        guard let action = InstantCommands.action(for: request) else { return nil }
        if case .openApp(let name) = action, InstantCommands.usesReachVerb(request) {
            guard await isInstalled(name) else { return nil }
        }
        return action
    }

    /// Carries out a simple request. False when the model should have it after all.
    private func instant(_ action: Action, _ run: Run) async -> Bool {
        switch await carryOut(action, run) {
        case .done: finish(run, "Done.")
        case .forTheModel: return false
        case .over: break
        }
        return true
    }

    /// Opens one thing after another, each as a step of its own. False when the model should have what is left.
    private func openEach(_ opens: [SpokenOpen], _ run: Run) async -> Bool {
        for (index, open) in opens.enumerated() {
            switch await carryOut(open.action, run) {
            case .done:
                continue
            case .over:
                return true
            case .forTheModel:
                let done = openedEarly(run) + opens[..<index]
                if !done.isEmpty {
                    run.note = Self.openedNote(run.request, done) + run.note
                    run.request = opens[index...].map { $0.verb + " " + $0.name }.joined(separator: " and ")
                }
                return false
            }
        }
        finish(run, "Done.")
        return true
    }

    /// One action that needs no model: looked at, checked by the gate, asked about if need be, then done.
    private func carryOut(_ action: Action, _ run: Run) async -> Simple {
        // A pause meanwhile is seen below.
        if !Self.isOnlyOpening(action), await waitForKeyUp(run) == .over { return .over }
        let now = await look(for: action)
        guard isAlive(run) else { return .over }
        if run.isPaused {
            guard await wait(run) else { return .over }
            return await carryOut(action, run)
        }
        guard InstantCommands.fits(action, in: now.app) else { return .forTheModel }
        let outcome: Outcome
        switch run.gate.check(instant: action, now: now) {
        case .run(let resolved):
            // Nothing reads the window after this, so there is nothing to wait for.
            outcome = await act(action, resolved, now: now, run, settles: false)
        case .needsConfirmation(let request, let marker):
            if run.practice {
                run.practised.append("ask before: \(request.title)")
                outcome = .carryOn
            } else if run.batch?.isQuiet == false {
                // Asked later, about the screen as it is then.
                guard await waitUntilQuiet(run, "Will ask: \(request.title)") != .over else { return .over }
                return await carryOut(action, run)
            } else {
                outcome = await confirmThenAct(action, request, marker, run, settles: false)
            }
        case .refused(let reason):
            close(run, with: .failed(reason))
            return .over
        case .budgetExhausted, .notAnAction:
            end(run, with: .failed("Swoop could not do that."))
            return .over
        }
        guard isAlive(run) else { return .over }
        switch outcome {
        case .carryOn:
            return .done
        case .failure(_, let message):
            // "open Gmail" may name no app; the model can find another way.
            switch action {
            case .openApp, .openSite: return .forTheModel
            default: break
            }
            close(run, with: .failed(message))
        case .again:
            // Opening an app twice does no harm, so after a pause it is tried again and the rest still follows.
            if case .openApp = action, run.isPaused {
                guard await wait(run) else { return .over }
                return await carryOut(action, run)
            }
            close(run, with: .failed("That was interrupted, so it may not have been done."))
        case .over:
            break
        }
        return .over
    }

    // MARK: Words

    /// Opening sends no clicks or keys, so it does no harm while the talk key is held.
    private static func isOnlyOpening(_ action: Action) -> Bool {
        switch action {
        case .openApp, .openSite, .wait: return true
        case .click, .type, .key, .scroll, .quitApp: return false
        }
    }

    /// The model must never press the talk key, which would turn the microphone on.
    private func isHoldKey(_ stroke: KeyStroke) -> Bool {
        stroke.canonicalKey == "space" && stroke.modifiers == holdKeyModifiers
    }

    /// Failures of one reply, which another attempt or a stronger model may get past.
    private static func mayRetry(_ error: BrainError) -> Bool {
        switch error {
        case .endedAtOnce, .processExited, .timedOut, .brokenStream, .oversizeLine, .replyRestarted, .replyCutShort,
             .emptyReply, .overloaded:
            return true
        default:
            return false
        }
    }

    private static func name(_ choice: ModelChoice) -> String {
        switch choice {
        case .auto: return "Auto"
        case .fixed(let tier): return tier.displayName
        }
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Something went wrong."
    }
}
