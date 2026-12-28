import Foundation
import SwoopActing
import SwoopBrain
import SwoopCore
import SwoopShared

/// What happens while the user is still speaking: only apps and the fixed websites are opened or brought to the
/// front, through the same gate as every other action. No keys or scrolls: the talk key is still down.
extension TaskCoordinator {
    /// One recording, and what was opened while it went on.
    @MainActor
    final class Listening {
        /// Shared with the task that follows, so that early steps count towards its limit.
        let gate: StepGate
        let mark: StopGate.Mark
        /// Opens that were started or are waiting their turn. None is started a second time.
        var tried: [SpokenOpen] = []
        /// Names, in lower case, that no app was found for. A longer name may still come.
        var missing: Set<String> = []
        /// The latest words heard.
        var words = ""
        /// The model last warmed for these words.
        var warmed: ModelTier?
        var done: [(open: SpokenOpen, practised: Bool)] = []
        /// No more early opens.
        var isBlocked = false
        /// Something asked for could not be done, so nothing asked for after it is done early.
        var isAbandoned = false
        var isStopped = false
        /// The mouse or keyboard was used while speaking: nothing more is opened early.
        var isInterrupted = false
        /// An app was started but never came to the front, so the rest must not assume it did.
        var isOutOfFront = false
        /// Waits for the last name to stay the same.
        var timer: Task<Void, Never>?
        var timed: SpokenOpen?
        var chain: Task<Void, Never>?
        /// The front window, read while the user speaks.
        var look: Task<PreparedLook?, Never>?
        /// Gets the capture ready, when a picture will be wanted.
        var warming: Task<Void, Never>?
        /// The reading is no longer wanted, so no capture is started.
        var isLookDropped = false

        init(gate: StepGate, mark: StopGate.Mark) {
            self.gate = gate
            self.mark = mark
        }

        func stopTimer() {
            timer?.cancel()
            timer = nil
            timed = nil
        }
    }

    // MARK: While the user is speaking

    func voiceBegan() {
        if let old = listening { dropLook(old) }
        listening?.stopTimer()
        listening = nil
        unsent = nil
        releasedAt = nil
        recent.prune(at: now())
        // Without double Escape nothing is opened early. Submitting reports the problem.
        guard current == nil, startMonitoring() == nil else { return }
        let fresh = Listening(gate: StepGate(asksLess: asksLess), mark: hands.mark)
        listening = fresh
        prepareLook(fresh)
    }

    func voiceHeard(_ words: String) {
        guard let listening else { return }
        warmModel(for: words, listening)
        guard !listening.isBlocked else { return }
        listening.words = words
        var last: SpokenOpen?
        for open in SpokenOpens.read(words).opens {
            if listening.missing.contains(open.name.lowercased()) {
                // What comes after "go to" something unknown may belong inside an app.
                if open.isReach { break }
                continue
            }
            if listening.tried.contains(where: { $0.isSame(as: open) }) { continue }
            if open.isComplete {
                openSoon(open, listening)
            } else {
                last = open
            }
        }
        guard let last else {
            listening.stopTimer()
            return
        }
        // The same name as before: its pause goes on.
        if listening.timed == last { return }
        listening.stopTimer()
        listening.timed = last
        let waitForPause = self.waitForPause
        listening.timer = Task { [weak self] in
            do { try await waitForPause(last.pause) } catch { return }
            guard let self, self.listening === listening, listening.timed == last, !listening.isBlocked else { return }
            listening.timed = nil
            self.openSoon(last, listening)
        }
    }

    /// Starts the model these words would most likely go to, so that it is ready when the key is let go. Routed on a
    /// copy, so nothing about the choice of model changes, and nothing is sent.
    private func warmModel(for words: String, _ listening: Listening) {
        var likely = router
        guard case .use(let tier) = likely.startTask(words).decision, tier != listening.warmed else { return }
        listening.warmed = tier
        model.warm(tier: tier)
    }

    /// The talk key was let go of.
    func talkReleased() {
        releasedAt = now()
        // Read again while the last words are worked out, so that the reading is fresh.
        if let listening { prepareLook(listening) }
    }

    /// What was said has been dealt with. A request has taken the time by now; "wait" or "continue" leaves it, and it
    /// must not be counted for a later task.
    func forgetRelease() {
        releasedAt = nil
    }

    /// Only short "open ..." commands: whatever was lost from the end, opening these does no harm. A long name is
    /// more likely other words run into it.
    func mayRunUnfinished(_ text: String) -> Bool {
        let spoken = SpokenOpens.read(text)
        return !spoken.opens.isEmpty && spoken.tail.isEmpty
            && spoken.opens.allSatisfy { !$0.isReach && $0.name.split(separator: " ").count <= 3 }
    }

    func voiceEnded(unsent text: String?) {
        releasedAt = nil
        guard let ended = listening else { return }
        listening = nil
        ended.stopTimer()
        ended.isBlocked = true
        dropLook(ended)
        if let text, ended.chain != nil { unsent = (text, ended, now().advanced(by: .seconds(60))) }
    }

    private func openSoon(_ open: SpokenOpen, _ listening: Listening) {
        listening.tried.append(open)
        let before = listening.chain
        listening.chain = Task { [weak self] in
            await before?.value
            await self?.openEarly(open, listening)
        }
    }

    /// Whether an early open may still go ahead.
    private func mayOpen(_ listening: Listening) -> Bool {
        // A recording that was sent goes on with what it had started on.
        let isWanted = self.listening === listening || current?.early === listening
        return isWanted && !listening.isAbandoned && !listening.isStopped && !listening.isInterrupted && current?.isPaused != true
    }

    private func openEarly(_ open: SpokenOpen, _ listening: Listening) async {
        await cleanup?.value
        guard mayOpen(listening) else { return }
        if open.isReach, case .openApp(let name) = open.action, !(await isInstalled(name)) {
            if open.isComplete {
                listening.isBlocked = true
                listening.isAbandoned = true
            } else {
                // The name may still be growing.
                listening.tried.removeAll { $0 == open }
                listening.missing.insert(open.name.lowercased())
                if self.listening === listening { voiceHeard(listening.words) }
            }
            return
        }
        guard mayOpen(listening) else { return }
        let now = await screen.glance()
        guard mayOpen(listening) else { return }
        guard case .run(let resolved) = listening.gate.check(instant: open.action, now: now) else {
            listening.isBlocked = true
            return
        }
        let title = ActionDescriber.describe(open.action, snapshot: now, point: nil)
        if isPracticeMode {
            listening.done.append((open, true))
            presenter?.showEarly("Practice: \(title)")
            return
        }
        do {
            let session = try hands.begin(since: listening.mark)
            try await session.perform(resolved, checkedIn: now.app)
        } catch {
            switch error as? ActingError {
            case .appNotFound?:
                // Nothing was done, and this may be only the start of a name.
                listening.tried.removeAll { $0 == open }
                listening.missing.insert(open.name.lowercased())
                if self.listening === listening { voiceHeard(listening.words) }
            // It was launched all the same, so it is not launched again.
            case .appNotInFront?, .appTooSlow?:
                listening.isBlocked = true
                listening.isOutOfFront = true
                listening.done.append((open, false))
            default:
                listening.isBlocked = true
            }
            return
        }
        listening.done.append((open, false))
        presenter?.showEarly("\(title): done.")
    }

    /// Takes what was already opened out of the task. False when that leaves nothing to do.
    func leaveOutEarly(_ run: Run) -> Bool {
        let done = openedEarly(run)
        guard let rest = SpokenOpens.read(run.request).rest(without: done) else { return true }
        record(done, run)
        run.note = Self.openedNote(run.request, done)
        run.request = rest
        return !rest.isEmpty
    }

    func openedEarly(_ run: Run) -> [SpokenOpen] {
        // What was only practised was not done, if this task is real.
        (run.early?.done ?? []).filter { run.practice || !$0.practised }.map { $0.open }
    }

    /// Counts what was opened while the user spoke as part of the task.
    func record(_ done: [SpokenOpen], _ run: Run) {
        for open in done {
            run.steps.append(TaskStep(open.action))
            if run.practice { run.practised.append("Open \(open.name)") }
        }
    }

    static func openedNote(_ request: String, _ done: [SpokenOpen]) -> String {
        let names = done.map(\.name).joined(separator: ", ")
        return " (Note from Swoop: the whole request was \"\(request)\". Already opened: \(names). "
            + "Do not open that again; do only the rest.)"
    }
}
