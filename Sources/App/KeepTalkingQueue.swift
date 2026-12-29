import SwoopCore
import SwoopInterface
import SwoopShared

/// Runs the commands of a user who keeps talking: one at a time and in order, each as a task of its own.
///
/// Rules it keeps, on top of those of the task loop:
/// - A stop, a lost monitor or used-up steps end everything, also what waits.
/// - The gate stays open between two commands, so that touching the mouse there is noticed and holds the rest.
/// - A command that failed, was refused or was answered with no holds what follows, unless that only opens something.
/// - Risky and unclear commands, and everything behind them, start only when the user has finished talking. So do all
///   questions, and all clicks and keys while the talk key is held.
extension TaskCoordinator {
    static let oneOfSeveralNote = " (Note from Swoop: this is one of several commands the user is giving one after another. "
        + "Do only this one, then send done.)"
    static let goesOnNote = " (Note from Swoop: this may go on from the command before.)"
    static let failedBeforeNote = " (Note from Swoop: the command before this one did not work.)"

    // MARK: Starting

    /// Starts the next command, if it may start now.
    func advance() {
        guard let batch else { return }
        defer { if self.batch === batch { showCommands(batch) } }
        guard current == nil else { return }
        guard let item = batch.firstWaiting else {
            if batch.microphone == .on {
                if batch.hold == nil, !batch.items.isEmpty { presenter?.show(status: .listening) }
            } else if batch.isQuiet || batch.items.isEmpty {
                finish(batch)
            }
            return
        }
        guard batch.hold == nil else { return }
        guard item.wait == nil || batch.isQuiet else {
            presenter?.show(status: batch.microphone == .on ? .listening : .thinking)
            return
        }
        if batch.session == nil {
            do {
                batch.session = try hands.begin(since: batch.mark)
            } catch {
                finish(batch, with: .failed(Self.message(error)))
                return
            }
        }
        let run = makeRun(item, batch)
        run.batch = batch
        run.mark = batch.mark
        run.session = batch.session
        item.run = run
        item.state = .running
        item.asks = nil
        batch.hasFailed = false
        batch.warmed = nil
        start(run)
    }

    private func makeRun(_ item: Item, _ batch: Batch) -> Run {
        if let old = item.changes {
            let run = amended(old, with: item.parts.last?.text ?? item.text)
            run.practice = run.practice || batch.practice
            return run
        }
        let run = Run(request: item.text, practice: batch.practice, gate: batch.gate)
        run.earlier = recent.words(at: now())
        run.watch = Stopwatch(releasedAt: nil, textAt: now())
        // A single command after all is a request like any other.
        if batch.items.count > 1 || batch.microphone == .on { run.note = Self.oneOfSeveralNote }
        if item.goesOn { run.note += Self.goesOnNote }
        if batch.hasFailed { run.note += Self.failedBeforeNote }
        return run
    }

    // MARK: Ending one command

    /// What becomes of the rest when one command has ended.
    func closed(_ run: Run, _ batch: Batch, with status: AssistantStatus, isDone: Bool) {
        let item = batch.items.first { $0.run === run }
        var reason: String?
        switch status {
        case .finished(let text) where isDone:
            item?.state = .done(text)
            // Only what was done can be referred back to.
            if run.words.count == 1 { remember(run.words[0]) }
        case .finished(let text):
            item?.state = .notDone(text, isFailure: false)
            reason = text
        case .failed(let text):
            item?.state = .notDone(text, isFailure: true)
            reason = text
        case .idle, .listening, .thinking, .acting, .awaitingConfirmation, .paused:
            item?.state = .notDone("Not done", isFailure: true)
            reason = "Not done."
        }
        batch.hasFailed = reason != nil
        if run.isPaused {
            batch.session = nil
            if batch.hasWaiting { hold(batch, run.pauseReason) }
        } else if let reason, let next = batch.firstWaiting, !next.standsAlone {
            hold(batch, "\(reason) Say continue, or choose Resume, for the rest.")
        }
        advance()
        // There may be room for more commands now.
        if self.batch === batch, batch.microphone == .on { readOn(batch) }
    }

    // MARK: Holding

    func hold(_ batch: Batch, _ reason: String) {
        guard batch.hold == nil else { return }
        batch.hold = reason
        presenter?.show(status: .paused(reason))
        showCommands(batch)
    }

    /// Goes on after a pause, on the user's say-so.
    func release(_ batch: Batch) {
        if let run = current {
            if run.isPaused { resume() }
            return
        }
        guard batch.hold != nil else { return }
        batch.forgetHold()
        // The mouse may have closed the gate. The mark still tells whether there was a stop.
        batch.session = nil
        advance()
    }

    /// The user did something while no command was running.
    func interrupted(_ batch: Batch, _ interrupt: UserInterrupt) {
        switch interrupt {
        case .stop:
            hands.stop()
            finish(batch, with: .finished("Stopped."))
        case .monitoringLost:
            hands.stop()
            finish(batch, with: .failed("Swoop can no longer see double Escape, so it stopped."))
        case .userInput:
            batch.session = nil
            // With nothing waiting there is nothing to hold, and a later command is asked for after this.
            guard batch.hasWaiting else { return }
            hands.pause()
            batch.touched(at: now())
            hold(batch, Self.touchedText)
        }
    }

    // MARK: Waiting for the end of talking

    enum Quiet {
        case goOn, paused, over
    }

    /// Waits until the user has finished talking. At once for a task of its own.
    func waitUntilQuiet(_ run: Run, _ why: String) async -> Quiet {
        guard isAlive(run) else { return .over }
        guard let batch = run.batch, !batch.isQuiet else { return .goOn }
        let item = batch.items.first { $0.run === run }
        item?.asks = why
        let pauses = run.pauses
        let isOpen = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            run.quietWaiter = continuation
            readOn(batch)
        }
        item?.asks = nil
        guard isOpen, isAlive(run) else { return .over }
        return run.isPaused || run.pauses != pauses ? .paused : .goOn
    }

    /// While Control and Shift are held, a click would be a right click and a letter a shortcut.
    func waitForKeyUp(_ run: Run) async -> Quiet {
        guard run.batch?.source == .key else { return isAlive(run) ? .goOn : .over }
        return await waitUntilQuiet(run, "When you let go")
    }

    // MARK: The end of all

    /// Everything is done, or was dropped.
    private func finish(_ batch: Batch) {
        finish(batch, with: summary(batch))
    }

    /// Ends the whole batch. What was not done stays undone; after a failure its words are left to be checked.
    func finish(_ batch: Batch, with status: AssistantStatus?) {
        guard self.batch === batch else { return }
        self.batch = nil
        batch.stopTimers()
        batch.session = nil
        let wasOn = batch.microphone == .on
        batch.microphone = .off
        var left: [String] = []
        for item in batch.items {
            if item.state == .waiting { left.append(item.text) }
            if item.state == .waiting || item.state == .running { item.state = .notDone("Not done", isFailure: false) }
        }
        if wasOn {
            let heard = batch.ledger.pending
            if CommandSplitter.last(heard) != .nothing { left.append(heard.text) }
            talk?.stopListening()
        }
        if let status { presenter?.show(status: status) }
        if case .failed(let reason)? = status, !left.isEmpty {
            leaveForChecking(left, reason, batch)
        } else if let notice = batch.checkNotice {
            // The status took it off the screen.
            talk?.keepForChecking("", notice: notice)
        }
        talk?.showCommands(batch.items.count > 1 ? view(batch) : nil)
        // They hold each other.
        for item in batch.items {
            item.run = nil
            item.changes = nil
        }
    }

    private func summary(_ batch: Batch) -> AssistantStatus? {
        if batch.wasStopped { return .finished("Stopped.") }
        guard let first = batch.items.first else { return nil }
        var done = 0
        var answers: [String] = []
        var undone: [String] = []
        var hasFailure = false
        for item in batch.items {
            switch item.state {
            case .done(let text):
                done += 1
                if text != "Done." { answers.append(text) }
            case .notDone(let why, let isFailure):
                undone.append("“\(item.text)” (\(why))")
                hasFailure = hasFailure || isFailure
            case .waiting, .running: break
            }
        }
        if batch.items.count == 1 {
            switch first.state {
            case .done(let text): return .finished(text)
            case .notDone(let why, let isFailure): return isFailure ? .failed(why) : .finished(why)
            case .waiting, .running: return nil
            }
        }
        var parts = done == 0 ? [] : ["Done: \(done) \(done == 1 ? "command" : "commands")."]
        parts += answers
        if !undone.isEmpty { parts.append("Not done: \(undone.joined(separator: ", ")).") }
        let text = parts.joined(separator: " ")
        return hasFailure ? .failed(text) : .finished(text)
    }

    // MARK: The list

    func showCommands(_ batch: Batch) {
        guard self.batch === batch else { return }
        talk?.showCommands(view(batch))
    }

    private func view(_ batch: Batch) -> KeepTalkingView {
        let rows = batch.items.map { item in
            SpokenCommandRow(id: item.id, text: item.text, state: rowState(item, batch))
        }
        let isOn = batch.microphone == .on
        // With the microphone off, the status line says why it is paused.
        let pause = isOn ? batch.hold ?? current.flatMap { $0.isPaused ? $0.pauseReason : nil } : nil
        return KeepTalkingView(
            rows: rows, pending: isOn ? batch.ledger.pending.text : "", note: pause ?? batch.note,
            isOpen: batch.items.contains { $0.state == .waiting || $0.state == .running })
    }

    private func rowState(_ item: Item, _ batch: Batch) -> SpokenCommandRow.State {
        switch item.state {
        case .waiting: return item.wait != nil && !batch.isQuiet ? .waitingForEnd : .waiting
        case .running: return .doing(item.run?.isPaused == true ? "Paused" : item.asks)
        case .done(let text): return .done(text == "Done." ? nil : text)
        case .notDone(let why, _): return .notDone(why)
        }
    }
}
