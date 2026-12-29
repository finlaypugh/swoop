import SwoopActing
import SwoopCore
import SwoopInterface
import SwoopShared

/// Keep talking: takes in speech while commands are being carried out, and cuts it into commands.
///
/// Who listens is this code, not a model. Everything taken from the speech is the user's own words. Each command then
/// runs as a task of its own, one after the other, through the one gate of the recording (see KeepTalkingQueue.swift).
/// Used only while the switch in the menu is on.
extension TaskCoordinator {
    /// The commands of one recording, and of later ones made before they were done. They share one gate, so together
    /// they have the steps of one task, and one mark, so that a stop ends them all.
    @MainActor
    final class Batch {
        enum WordHold {
            /// "No". What follows may change the last command, and then it goes on.
            case no
            /// "Wait", or "don't" with more. Only "continue" or Resume goes on.
            case wait
        }

        /// What to go back to when Speech finds that it heard the first words wrong.
        struct TakingBack {
            let since: ContinuousClock.Instant
            let hasPaused: Bool
            let heldByWord: WordHold?
            let wasHeldForTalk: Bool
            let resumesAtEnd: Bool
        }

        enum Microphone {
            case on
            /// Everything was said, but the talk key's modifiers may still be down.
            case letGo
            case off
        }

        let gate: StepGate
        /// Taken when the microphone came on. Nothing runs after a later stop.
        var mark: StopGate.Mark
        var session: (any ActionSession)?
        /// Once practised, always practised: earlier steps never happened.
        var practice: Bool
        var source = TalkSource.button
        var microphone = Microphone.off
        /// Counts the recordings.
        var recordings = 0
        var items: [Item] = []
        var ledger = SpeechLedger()
        /// The last number given to words handed over from the ledger.
        var lastPiece = 0

        /// Why no command starts. The task that is running has its own reason.
        var hold: String?
        /// Held since before the user began to talk, so a new command goes on with everything.
        var isHeldForTalk = false
        /// Held because the user said so.
        var heldByWord: WordHold?
        /// Held at the first sign that the user takes something back, before all of it was said.
        var takingBack: TakingBack?
        /// The user clicked the microphone off, which alone caused the pause. Goes on if the last words allow it.
        var resumesAtEnd = false
        /// When the user's mouse or keyboard last held it.
        var touchedAt: ContinuousClock.Instant?

        /// The last thing that ended was a command that did not work.
        var hasFailed = false
        var wasStopped = false
        var note: String?
        /// Why words were left in the text field. Said again at the end.
        var checkNotice: String?
        /// The model last warmed.
        var warmed: ModelTier?
        /// Reads the words again after a pause.
        var timer: Task<Void, Never>?
        /// Turns the button's microphone off when all that is left waits for that.
        var silence: Task<Void, Never>?

        init(gate: StepGate, mark: StopGate.Mark, practice: Bool) {
            self.gate = gate
            self.mark = mark
            self.practice = practice
        }

        /// The user has finished talking and has let go of the key. Only now may a question be shown.
        var isQuiet: Bool { microphone == .off }
        /// The talk key may be down, so no clicks and keys now.
        var needsKeyUp: Bool { !isQuiet && (source == .key || microphone == .letGo) }
        var firstWaiting: Item? { items.first { $0.state == .waiting } }
        var hasWaiting: Bool { firstWaiting != nil }

        func forgetHold() {
            hold = nil
            isHeldForTalk = false
            heldByWord = nil
            takingBack = nil
            resumesAtEnd = false
            touchedAt = nil
        }

        func touched(at time: ContinuousClock.Instant) {
            isHeldForTalk = false
            takingBack = nil
            resumesAtEnd = false
            touchedAt = time
        }

        func stopTimers() {
            timer?.cancel()
            timer = nil
            silence?.cancel()
            silence = nil
        }
    }

    /// One command.
    @MainActor
    final class Item {
        enum State: Equatable {
            case waiting
            case running
            case done(String)
            /// Holds why. Something the user called off is no failure.
            case notDone(String, isFailure: Bool)
        }

        let id: Int
        /// The words it is made of, by the number under which the ledger knows them.
        var parts: [(piece: Int, text: String)]
        /// Why it must not start before the user has finished talking.
        var wait: CommandSplitter.Wait?
        /// It must wait whatever its words are, because they were followed by something that takes them back.
        var isTakenBack = false
        var standsAlone = false
        /// It did not start like a command, so it may go on from the one before.
        var goesOn = false
        /// The task that it changes.
        var changes: Run?
        /// How many of the parts that task had already.
        var partsBeforeChange = 0
        var state = State.waiting
        var run: Run?
        /// What the task is waiting for the end of talking with.
        var asks: String?

        var text: String { parts.map(\.text).joined(separator: " ") }
        /// Everything said since the task that it changes.
        var changeText: String { parts.dropFirst(partsBeforeChange).map(\.text).joined(separator: " ") }

        init(id: Int, text: String) {
            self.id = id
            parts = [(id, text)]
        }
    }

    /// Most commands waiting at once. More words stay as they are until there is room.
    static let mostWaiting = 10
    /// With the button, and only a command left that waits for the end: silence for this long is the end.
    static let endingSilence = Duration.seconds(4)
    /// A click on the microphone soon after a pause only turns it off. The way there caused the pause.
    static let clickAfterPause = Duration.seconds(3)
    static let firmInputMargin = Duration.seconds(1)
    /// Looks at the talk key this often, and this many times, after the end of talking.
    static let keyInterval = Duration.milliseconds(50)
    static let keyLooks = 60

    static let touchedText = "Paused because you used the mouse or keyboard."
    static let saidWaitText = "Paused because you said so. Say continue, or choose Resume."
    static let calledOffText = "You called that off. Say continue, or choose Resume, for the rest."
    static let keyDownText = "Let go of Control and Shift, then choose Resume."
    static let unsureNotice = "Swoop is not sure of the last words."
    static let restNotice = "What was left is in the text field. Check it, then choose Go."
}

extension TaskCoordinator {
    /// Joins the interface and the task loop. Each holds the other weakly.
    func connect(to interface: InterfaceController) {
        interface.delegate = self
        interface.onTalkKeyReleased = { [weak self] in self?.talkReleased() }
        interface.onSpokenHandled = { [weak self] in self?.forgetRelease() }
        interface.keepTalking = self
        onEmergencyStop = { [weak interface] in interface?.cancelButtonMicrophone() }
        talk = interface
    }
}

extension TaskCoordinator: KeepTalkingHandling {
    var isCarryingOutCommands: Bool {
        guard let run = current else { return false }
        return !run.isPaused && run.quietWaiter == nil
    }

    func talkAsked(from source: TalkSource) {
        // The key is down before anything watches it, so its release would look like the user's input.
        if source == .key, !isMonitoring { talkKeyWentDown() }
        // A problem is reported once the microphone is on.
        _ = startMonitoring()
    }

    func talkBegan(from source: TalkSource) {
        if let listening { dropLook(listening) }
        listening?.stopTimer()
        listening = nil
        unsent = nil
        releasedAt = nil
        recent.prune(at: now())
        // Without double Escape nothing may run.
        if let problem = startMonitoring() {
            talk?.stopListening()
            presenter?.show(status: .failed(problem))
            return
        }
        let batch = self.batch ?? newBatch()
        self.batch = batch
        batch.recordings += 1
        batch.source = source
        batch.microphone = .on
        batch.ledger = SpeechLedger(startsAgainAfterPause: batch.ledger.startsAgainAfterPause ?? speechStartsAgain)
        batch.isHeldForTalk = batch.hold != nil || current?.isPaused == true
        batch.heldByWord = nil
        batch.takingBack = nil
        batch.resumesAtEnd = false
        batch.wasStopped = false
        batch.note = nil
        batch.checkNotice = nil
        showCommands(batch)
    }

    /// Takes in the task that is under way, if there is one, so that new commands follow it.
    private func newBatch() -> Batch {
        guard let run = current else {
            return Batch(gate: StepGate(asksLess: asksLess), mark: hands.mark, practice: isPracticeMode)
        }
        let batch = Batch(gate: run.gate, mark: run.mark ?? hands.mark, practice: run.practice || isPracticeMode)
        let item = Item(id: 0, text: run.words.joined(separator: ", "))
        item.state = .running
        item.run = run
        batch.items = [item]
        run.batch = batch
        return batch
    }

    func talkHeard(_ speech: HeardSpeech) {
        guard let batch, batch.microphone == .on else { return }
        switch speech {
        case .words(let text, let mark):
            hear(text, mark == .partial ? .partial : .phraseEnd, batch)
        case .startedAgain:
            batch.ledger.startAgain()
        case .soundLost:
            let left = batch.ledger.pending
            batch.ledger.startAgain(dropsPending: true)
            batch.note = "The microphone changed. Say the last words again."
            if CommandSplitter.last(left) != .nothing {
                leaveForChecking([left.text], "The microphone changed.", batch)
            }
        }
        readOn(batch)
    }

    func talkClickedOff() {
        // Getting to the microphone moves the mouse, which pauses. That alone is no reason to stay paused.
        guard let batch, let touchedAt = batch.touchedAt, batch.heldByWord == nil, batch.takingBack == nil else { return }
        let age = touchedAt.duration(to: now())
        // Only once the last words are known: they may be "stop".
        batch.resumesAtEnd = age < Self.clickAfterPause && !hasFirmInput(age + Self.firmInputMargin)
    }

    func talkEnded(_ end: TalkEnd) {
        releasedAt = nil
        guard let batch, batch.microphone == .on else { return }
        batch.stopTimers()
        batch.microphone = .letGo
        switch end {
        case .complete(let text):
            hear(text, .final, batch)
            takeRest(batch)
            if batch.resumesAtEnd, batch.heldByWord == nil { release(batch) }
        case .unsure(let text, let notice):
            if !text.isEmpty { hear(text, .partial, batch) }
            leaveRest(notice, batch)
        case .cancelled:
            // The rest of the words might have changed these.
            _ = dropUnsure(batch, "Not started")
        }
        speechStartsAgain = batch.ledger.startsAgainAfterPause ?? speechStartsAgain
        // A stop among the last words has ended everything.
        guard self.batch === batch else { return }
        letGo(batch)
    }

    // MARK: Cutting

    private func hear(_ text: String, _ mark: SpeechLedger.Mark, _ batch: Batch) {
        for change in batch.ledger.hear(text, mark, at: now()) {
            switch change {
            case .reworded(let piece, let words, let isSmall): reworded(piece, words, isSmall: isSmall, batch)
            case .lost:
                batch.note = "Swoop lost track of what was said. The rest waits until you have checked it."
            case .heardAgain(let words):
                // Never dropped as a repeat: it may be meant for what came in between.
                if let control = SpokenControl.read(words), control.onlyStops {
                    obey(control, words, batch)
                    continue
                }
                batch.note = "Swoop heard “\(words)” twice and counts it once."
            }
        }
    }

    /// Takes every command and control that is complete by now, and looks again when the next one may be.
    func readOn(_ batch: Batch) {
        batch.timer?.cancel()
        batch.timer = nil
        while self.batch === batch, batch.microphone == .on {
            let heard = batch.ledger.pending
            holdIfTakingBack(heard, batch)
            let isFull = batch.items.filter { $0.state == .waiting }.count >= Self.mostWaiting
            switch CommandSplitter.read(heard, unchangedFor: batch.ledger.unchangedTime(at: now())) {
            case .cut(let cut):
                // Not at the cost of a "stop" behind it.
                if isFull, !CommandSplitter.endsInStopping(heard) { break }
                add(cut, of: heard, to: batch)
                continue
            case .control(let control, let count):
                _ = take(count, batch)
                obey(control, Self.words(count, of: heard), batch)
                continue
            case .askAgain(let time):
                let waitForPause = self.waitForPause
                batch.timer = Task { [weak self, weak batch] in
                    do { try await waitForPause(time) } catch { return }
                    guard !Task.isCancelled, let self, let batch else { return }
                    self.readOn(batch)
                }
            case .untilTalkingEnds, .nothing:
                break
            }
            warmModel(for: heard.text, batch)
            break
        }
        guard self.batch === batch else { return }
        watchSilence(batch)
        showCommands(batch)
    }

    private func take(_ count: Int, _ batch: Batch) -> Int {
        // The words are complete, so there is no going back.
        batch.takingBack = nil
        batch.lastPiece += 1
        batch.ledger.take(words: count, as: batch.lastPiece)
        return batch.lastPiece
    }

    private static func words(_ count: Int, of heard: HeardWords) -> String {
        heard.text.split(whereSeparator: \.isWhitespace).prefix(count).joined(separator: " ")
    }

    /// Starts the model the next command would most likely go to. Routed on a copy, and nothing is sent.
    private func warmModel(for words: String, _ batch: Batch) {
        guard current == nil, !words.isEmpty else { return }
        var likely = router
        guard case .use(let tier) = likely.startTask(words).decision, tier != batch.warmed else { return }
        batch.warmed = tier
        model.warm(tier: tier)
    }

    /// Nobody will click when they cannot reach the mouse, so silence turns the microphone off once all that is left
    /// waits for that.
    private func watchSilence(_ batch: Batch) {
        let isBlocked = current.map { $0.quietWaiter != nil && !$0.isPaused }
            ?? (batch.hold == nil && batch.firstWaiting?.wait != nil)
        guard batch.source == .button, batch.microphone == .on, isBlocked,
              CommandSplitter.last(batch.ledger.pending) == .nothing else {
            batch.silence?.cancel()
            batch.silence = nil
            return
        }
        guard batch.silence == nil else { return }
        let waitForPause = self.waitForPause
        batch.silence = Task { [weak self, weak batch] in
            do { try await waitForPause(Self.endingSilence) } catch { return }
            guard !Task.isCancelled, let self, let batch, self.batch === batch else { return }
            batch.silence = nil
            self.talk?.finishListening()
        }
    }

    // MARK: Commands

    private func add(_ cut: CommandSplitter.Cut, of heard: HeardWords, to batch: Batch) {
        let last = batch.items.last
        let before = batch.takingBack
        let piece = take(cut.wordCount, batch)
        let open = batch.items.filter { $0.state == .waiting || $0.state == .running }.map(\.text)
        let words = HeardWords(Self.words(cut.wordCount, of: heard))
        let meaning = open.isEmpty ? nil : SpokenControl.meaning(of: words, open: open)
        switch meaning {
        case .change:
            // "Don't click that", "stop, that's wrong": never something new to do.
            if let last {
                change(last, with: cut.text, piece: piece, batch)
                return
            }
        case .unclear: holdByWord(.wait, batch)
        case .command:
            // It was held at "stop", but "stop the music" is about something else.
            if let before { goBack(to: before, batch) }
        case nil: break
        }
        if meaning == nil, cut.isContinuation, let last {
            // "No" and then "the second one".
            if batch.heldByWord == .no {
                change(last, with: cut.text, piece: piece, batch)
                return
            }
            if last.state == .waiting {
                last.parts.append((piece, cut.text))
                check(last)
                advance()
                return
            }
        }
        let item = Item(id: piece, text: cut.text)
        item.standsAlone = cut.standsAlone && !cut.isContinuation
        // What does not start like a command may still turn out to be anything.
        item.wait = cut.isContinuation ? cut.wait ?? .limited : cut.wait
        item.goesOn = cut.isContinuation && last != nil
        item.isTakenBack = cut.isTakenBack
        append(item, to: batch)
    }

    /// A command that did not come from the microphone.
    func add(_ text: String, to batch: Batch) {
        batch.lastPiece += 1
        append(Item(id: batch.lastPiece, text: text), to: batch)
    }

    private func append(_ item: Item, to batch: Batch) {
        batch.items.append(item)
        batch.wasStopped = false
        if batch.hold == nil, current?.isPaused != true { batch.heldByWord = nil }
        // As when talking over a task: new words are the user's say-so to go on.
        if batch.isHeldForTalk { release(batch) }
        advance()
    }

    /// The words of a command changed before it started, so it is judged again.
    private func check(_ item: Item) {
        guard case .cut(let cut) = CommandSplitter.last(HeardWords(item.text)) else { return }
        item.wait = cut.isContinuation || item.isTakenBack ? cut.wait ?? .limited : cut.wait
        item.standsAlone = cut.standsAlone && !cut.isContinuation && !item.isTakenBack
    }

    /// Speech hears words that were already taken differently now.
    private func reworded(_ piece: Int, _ words: String, isSmall: Bool, _ batch: Batch) {
        guard let item = batch.items.first(where: { $0.parts.contains { $0.piece == piece } }),
              let index = item.parts.firstIndex(where: { $0.piece == piece }),
              case .cut(let cut) = CommandSplitter.last(HeardWords(words)) else { return }
        let before = item.parts[index].text
        guard cut.text != before else { return }
        switch item.state {
        case .waiting:
            item.parts[index].text = cut.text
            check(item)
        case .running:
            guard !isSmall, let run = item.run else { return }
            hands.pause()
            batch.touchedAt = nil
            batch.isHeldForTalk = false
            pause(run, "Swoop first heard “\(before)”, now “\(cut.text)”.")
        case .done:
            guard !isSmall else { return }
            let words = "Swoop did “\(before)”, but now heard “\(cut.text)”."
            batch.note = words
            if current == nil, batch.hasWaiting { hold(batch, words) }
        case .notDone:
            break
        }
    }

    // MARK: Said about the commands

    /// The first words may take back what is being done, so nothing goes on until they are all there.
    private func holdIfTakingBack(_ heard: HeardWords, _ batch: Batch) {
        guard SpokenControl.opening(of: heard) != nil else {
            guard let before = batch.takingBack, !heard.text.isEmpty else { return }
            // Speech heard them wrong at first.
            goBack(to: before, batch)
            return
        }
        guard batch.takingBack == nil, current != nil || batch.hasWaiting else { return }
        let isHeld = batch.hold != nil || current?.isPaused == true
        let before = Batch.TakingBack(
            since: now(), hasPaused: !isHeld, heldByWord: batch.heldByWord, wasHeldForTalk: batch.isHeldForTalk,
            resumesAtEnd: batch.resumesAtEnd)
        if !isHeld || batch.isHeldForTalk { holdByWord(.no, batch) }
        batch.resumesAtEnd = false
        batch.takingBack = before
    }

    /// The user took nothing back after all.
    private func goBack(to before: Batch.TakingBack, _ batch: Batch) {
        batch.takingBack = nil
        batch.heldByWord = before.heldByWord
        batch.isHeldForTalk = before.wasHeldForTalk
        batch.resumesAtEnd = before.resumesAtEnd
        guard before.hasPaused else { return }
        // The monitor does not report clicks and keys while everything is paused already.
        if hasFirmInput(before.since.duration(to: now())) { batch.touched(at: now()) } else { release(batch) }
    }

    private func holdByWord(_ word: Batch.WordHold, _ batch: Batch) {
        // "Wait, no" is still a "wait".
        if batch.heldByWord != .wait { batch.heldByWord = word }
        batch.isHeldForTalk = false
        batch.touchedAt = nil
        batch.resumesAtEnd = false
        guard current != nil || batch.hasWaiting else { return }
        hands.pause()
        if let run = current { pause(run, Self.saidWaitText) } else { hold(batch, Self.saidWaitText) }
    }

    /// None of these can answer a question: no question is on screen while the microphone is on.
    private func obey(_ control: SpokenControl, _ words: String, _ batch: Batch) {
        switch control {
        case .stop:
            stopCommands(batch)
        case .hold:
            holdByWord(Self.isOnlyNo(words) ? .no : .wait, batch)
        case .goOn:
            batch.heldByWord = nil
            release(batch)
        case .callOff:
            callOff(batch)
        case .change:
            if let last = batch.items.last {
                change(last, with: words, piece: batch.lastPiece, batch)
            } else {
                let item = Item(id: batch.lastPiece, text: words)
                item.wait = .limited
                append(item, to: batch)
            }
        case .stopListening:
            talk?.finishListening()
        }
    }

    /// "Stop": ends what runs and forgets what waits. The microphone stays on for what the user says next.
    private func stopCommands(_ batch: Batch) {
        if let run = current { detach(run, stopsHands: true) } else { hands.stop() }
        // Later commands are asked for after this stop. A double Escape in between still ends everything, because the
        // monitor reports it.
        batch.mark = hands.mark
        batch.session = nil
        batch.forgetHold()
        batch.note = nil
        batch.hasFailed = false
        batch.wasStopped = true
        for item in batch.items where item.state == .waiting || item.state == .running {
            item.state = .notDone("Stopped", isFailure: false)
        }
        presenter?.show(status: batch.microphone == .on ? .listening : .thinking)
    }

    /// "Scratch that": the last command only.
    private func callOff(_ batch: Batch) {
        guard let last = batch.items.last else { return }
        batch.resumesAtEnd = false
        switch last.state {
        case .waiting:
            last.state = .notDone("Called off", isFailure: false)
            batch.heldByWord = nil
            // With nothing left there is nothing to hold, and later commands are new.
            if current == nil, !batch.hasWaiting { batch.forgetHold() }
            advance()
        case .running:
            guard let run = current else { return }
            // What it was doing must not go on.
            hands.pause()
            batch.session = nil
            detach(run, stopsHands: false)
            last.state = .notDone("Called off", isFailure: false)
            batch.forgetHold()
            if batch.hasWaiting { hold(batch, Self.calledOffText) } else { advance() }
        case .done:
            batch.note = "“\(last.text)” was already done."
        case .notDone:
            break
        }
    }

    /// "No, the second one": changes the last command, whether or not it has started.
    private func change(_ item: Item, with words: String, piece: Int, _ batch: Batch) {
        // "Don't click that" says what not to do, and after "wait" nothing goes on by itself.
        let opening = SpokenControl.opening(of: HeardWords(words))
        let isRefusal = opening == .refusal || opening == .wait
        let staysHeld = isRefusal || batch.heldByWord == .wait
        let wait = Self.wait(forChange: words) ?? (isRefusal ? .limited : nil)
        switch item.state {
        case .waiting:
            item.parts.append((piece, words))
            check(item)
            item.wait = wait ?? item.wait
        case .running:
            guard let old = item.run, current === old else { return }
            hands.pause()
            batch.session = nil
            detach(old, stopsHands: false)
            item.partsBeforeChange = item.parts.count
            item.parts.append((piece, words))
            item.changes = old
            // Next in line, before what waits behind it.
            item.state = .waiting
            item.wait = wait
        case .done, .notDone:
            let new = Item(id: piece, text: words)
            new.changes = item.run
            new.wait = wait
            batch.items.append(new)
        }
        batch.wasStopped = false
        if staysHeld {
            holdByWord(.wait, batch)
        } else {
            if batch.heldByWord != nil || batch.isHeldForTalk { batch.forgetHold() }
            if current?.isPaused == true { release(batch) }
        }
        advance()
    }

    private static func isOnlyNo(_ words: String) -> Bool {
        let said = words.lowercased().split { !$0.isLetter }
        return said.allSatisfy { !["wait", "hold", "hang", "pause", "one"].contains($0) }
    }

    /// Why a change must wait. "No" and the like only say that it is one.
    private static func wait(forChange words: String) -> CommandSplitter.Wait? {
        let signs: Set<String> = [
            "no", "nope", "actually", "instead", "sorry", "i", "mean", "meant", "rather", "wait", "oh",
        ]
        let rest = words.split(whereSeparator: \.isWhitespace).drop {
            signs.contains($0.lowercased().filter(\.isLetter))
        }
        return CommandSplitter.wait(for: rest.joined(separator: " "))
    }

    // MARK: The end of talking

    /// Everything was heard to the end. What is left is one command, and what was said about the commands.
    private func takeRest(_ batch: Batch) {
        while self.batch === batch {
            let heard = batch.ledger.pending
            guard !heard.isUnsure else {
                leaveRest(Self.unsureNotice, batch)
                return
            }
            holdIfTakingBack(heard, batch)
            switch CommandSplitter.last(heard) {
            case .cut(let cut):
                add(cut, of: heard, to: batch)
            case .control(let control, let count):
                _ = take(count, batch)
                obey(control, Self.words(count, of: heard), batch)
            case .askAgain, .untilTalkingEnds, .nothing:
                return
            }
        }
    }

    /// Words may be missing or wrong. Only what is harmless still runs; the rest is left for the user to check.
    private func leaveRest(_ notice: String, _ batch: Batch) {
        // "Stop" counts however unsure the rest is.
        while self.batch === batch {
            let heard = batch.ledger.pending
            holdIfTakingBack(heard, batch)
            guard let (control, count) = CommandSplitter.leadingStop(heard) else { break }
            _ = take(count, batch)
            if control != .stopListening { obey(control, Self.words(count, of: heard), batch) }
        }
        guard self.batch === batch else { return }
        batch.takingBack = nil
        batch.resumesAtEnd = false
        var kept = dropUnsure(batch, "Check it below")
        let rest = batch.ledger.pending
        if case .cut(let cut) = CommandSplitter.last(rest) {
            if kept.isEmpty, !rest.isUnsure, !cut.isContinuation, cut.wait == nil, mayRunUnfinished(cut.text) {
                add(cut, of: rest, to: batch)
            } else {
                kept.append(rest.text)
            }
        }
        if kept.isEmpty {
            batch.note = notice
            // Said again at the end: with one command or none there is no list to show the note in. Words that are in the
            // text field already matter more.
            batch.checkNotice = batch.checkNotice ?? notice
        } else {
            leaveForChecking(kept, notice, batch)
        }
    }

    /// Drops the commands that waited for the end of talking, and what follows them unless it only opens something: "the
    /// first link" may mean another one when the command before it was not done. Returns their words.
    private func dropUnsure(_ batch: Batch, _ why: String) -> [String] {
        var dropped: [String] = []
        for item in batch.items where item.state == .waiting {
            guard item.wait != nil || (!dropped.isEmpty && !item.standsAlone) else { continue }
            item.state = .notDone(why, isFailure: false)
            dropped.append(item.text)
        }
        return dropped
    }

    func leaveForChecking(_ words: [String], _ notice: String, _ batch: Batch) {
        let whole = "\(notice) \(Self.restNotice)"
        batch.checkNotice = whole
        talk?.keepForChecking(words.joined(separator: " and then "), notice: whole)
    }

    /// The microphone is off. Clicks and keys, questions and commands that wait start once the talk key's modifiers are
    /// up too.
    private func letGo(_ batch: Batch) {
        // Also with the button: the key may have gone down since.
        guard !isTalkKeyUp() else {
            becomeQuiet(batch)
            return
        }
        let recording = batch.recordings
        let waitForPause = self.waitForPause
        Task { [weak self, weak batch] in
            for _ in 0..<Self.keyLooks {
                guard let self, !self.isTalkKeyUp() else { break }
                do { try await waitForPause(Self.keyInterval) } catch { return }
            }
            guard let self, let batch, self.batch === batch, batch.recordings == recording,
                  batch.microphone == .letGo else { return }
            if !self.isTalkKeyUp() {
                self.hands.pause()
                if let run = self.current { self.pause(run, Self.keyDownText) } else { self.hold(batch, Self.keyDownText) }
            }
            self.becomeQuiet(batch)
        }
        advance()
    }

    private func becomeQuiet(_ batch: Batch) {
        batch.microphone = .off
        if let run = current, let waiter = run.quietWaiter {
            run.quietWaiter = nil
            waiter.resume(returning: true)
        }
        advance()
        if self.batch === batch { showCommands(batch) }
    }
}
