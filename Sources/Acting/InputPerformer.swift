import Carbon.HIToolbox
import Foundation
import os
import SwoopShared

/// Something practice mode would have done. May hold text the user wanted typed: never write it to disk.
public struct PracticeEntry: Equatable, Sendable {
    public var action: ResolvedAction
    public var summary: String
}

/// Clicks, types, scrolls and controls apps, one action at a time. `begin` gives the object to act through.
public final class InputPerformer: Sendable {
    private struct State: Sendable {
        var practice: Bool
        /// Goes up at every switch of practice mode.
        var practiceSwitches = 0
        var isBusy = false
        var log: [PracticeEntry] = []
    }

    /// The conditions an action started under. When one no longer holds, the action ends.
    private struct Run: Sendable {
        let pass: StopGate.Pass
        let practice: Bool
        let practiceSwitches: Int
    }

    private let gate: StopGate
    private let poster: any EventPosting
    private let apps: any AppControlling
    private let layout: any KeyLayoutResolving
    private let surroundings: any Surroundings
    private let isSecureInputActive: @Sendable () -> Bool
    private let sleep: @Sendable (Double) async throws -> Void
    private let onPractice: (@Sendable (PracticeEntry) -> Void)?
    private let state: OSAllocatedUnfairLock<State>

    static let linesPerScrollStep = 3
    static let practiceLogLimit = 200
    /// Longest character macOS accepts in one key event, in UTF-16 units. It cuts longer ones.
    static let longestCharacter = 20
    /// Gap between events, so apps keep up.
    private static let settleTime = 0.008
    /// How often a wait looks for a stop.
    private static let waitSlice = 0.1

    public convenience init(
        gate: StopGate,
        practiceMode: Bool = false,
        onPractice: (@Sendable (PracticeEntry) -> Void)? = nil
    ) {
        self.init(
            gate: gate, practiceMode: practiceMode, poster: CGEventPoster(), apps: WorkspaceApps(),
            layout: SystemKeyLayout(), surroundings: LiveSurroundings(),
            isSecureInputActive: { IsSecureEventInputEnabled() },
            sleep: { try await Task.sleep(for: .seconds($0)) }, onPractice: onPractice)
    }

    /// Everything that touches the Mac must be given, so that no test can do so by accident.
    init(
        gate: StopGate,
        practiceMode: Bool = false,
        poster: any EventPosting,
        apps: any AppControlling,
        layout: any KeyLayoutResolving,
        surroundings: any Surroundings,
        isSecureInputActive: @escaping @Sendable () -> Bool,
        sleep: @escaping @Sendable (Double) async throws -> Void,
        onPractice: (@Sendable (PracticeEntry) -> Void)? = nil
    ) {
        self.gate = gate
        self.poster = poster
        self.apps = apps
        self.layout = layout
        self.surroundings = surroundings
        self.isSecureInputActive = isSecureInputActive
        self.sleep = sleep
        self.onPractice = onPractice
        self.state = OSAllocatedUnfairLock(initialState: State(practice: practiceMode))
    }

    /// Opens the gate and returns what may act until the next stop, pause or `begin`. Call it only on the user's
    /// say-so: a new request, a confirmation or a resume. Everything begun earlier can never act again.
    ///
    /// Throws `.stopped` if the user stopped after `mark`, and `.notMonitoring` if nobody watches for double Escape.
    public func begin(since mark: StopGate.Mark) throws -> any InputPerforming {
        BoundInput(performer: self, pass: try gate.open(since: mark))
    }

    /// While on, nothing is sent to the Mac; actions are only recorded.
    public var isPracticeMode: Bool { state.withLock { $0.practice } }

    /// Also ends an action that is running or waiting, with `.practiceModeChanged`.
    public func setPracticeMode(_ on: Bool) {
        state.withLock {
            guard $0.practice != on else { return }
            $0.practice = on
            $0.practiceSwitches += 1
        }
    }

    /// The most recent things practice mode would have done, oldest first.
    public var practiceLog: [PracticeEntry] { state.withLock { $0.log } }

    public func clearPracticeLog() {
        state.withLock { $0.log = [] }
    }

    fileprivate func perform(_ action: ResolvedAction, pass: StopGate.Pass) async throws {
        let run = state.withLock { Run(pass: pass, practice: $0.practice, practiceSwitches: $0.practiceSwitches) }
        try check(run)
        try validate(action)
        // An earlier action may still be letting go of its keys.
        while !claim() {
            try await sleep(Self.settleTime)
            try check(run)
        }
        defer { state.withLock { $0.isBusy = false } }

        if run.practice {
            if case .key(let stroke) = action { _ = try await resolve(stroke) }
            try check(run)
            record(action)
            return
        }
        try checkpoint(run)
        switch action {
        case .click(let point, let button, let count):
            try poster.checkAccess()
            try await click(at: point, button: button, count: count, run: run)
        case .type(let text):
            try poster.checkAccess()
            try await type(text, run: run)
        case .key(let stroke):
            try poster.checkAccess()
            try await press(stroke, run: run)
        case .scroll(let direction, let amount, let point):
            try poster.checkAccess()
            try await scroll(direction, amount: amount, at: point, run: run)
        case .openApp(let name):
            try await apps.open(named: name, check: { try self.checkpoint(run) })
        case .quitApp(let name):
            try await apps.quit(named: name, check: { try self.checkpoint(run) })
        case .wait(let seconds):
            var left = seconds
            while left > 0 {
                try checkpoint(run)
                try await sleep(min(left, Self.waitSlice))
                left -= Self.waitSlice
            }
        }
        // A stop during the last gap must not look like success. Secure input is not asked about: the action may have
        // moved on to a password field, and nothing more is sent.
        try check(run)
    }

    private func claim() -> Bool {
        state.withLock {
            if $0.isBusy { return false }
            $0.isBusy = true
            return true
        }
    }

    // MARK: Checks

    private func check(_ run: Run) throws {
        try Task.checkCancellation()
        try gate.validate(run.pass)
        if state.withLock({ $0.practiceSwitches }) != run.practiceSwitches { throw ActingError.practiceModeChanged }
    }

    /// Called before every event that presses or moves something, with nothing in between. Releases skip it.
    private func checkpoint(_ run: Run) throws {
        try check(run)
        if isSecureInputActive() { throw ActingError.secureInputActive }
    }

    private func mouseCheckpoint(at point: ScreenPoint?, _ run: Run) async throws {
        try checkpoint(run)
        if await surroundings.isSwoop(at: point) { throw ActingError.ownWindow }
        try checkpoint(run)
    }

    private func keyboardCheckpoint(_ target: KeyTarget, _ run: Run) async throws {
        try checkpoint(run)
        let now = await surroundings.keyTarget()
        if now == .swoop { throw ActingError.ownWindow }
        if now == .unknown || now != target { throw ActingError.focusChanged }
        try checkpoint(run)
    }

    /// Cancellation is picked up at the next checkpoint.
    private func settle() async {
        try? await sleep(Self.settleTime)
    }

    private func validate(_ action: ResolvedAction) throws {
        switch action {
        case .click(let point, _, let count):
            try validate(point)
            if !TaskLimits.clickCounts.contains(count) {
                throw ActingError.invalidAction("only single and double clicks")
            }
        case .type(let text):
            try Self.validate(text)
        case .scroll(_, let amount, let point):
            if let point { try validate(point) }
            if !TaskLimits.scrollSteps.contains(amount) {
                throw ActingError.invalidAction("the scroll distance is out of range")
            }
        case .wait(let seconds):
            if !TaskLimits.waitSeconds.contains(seconds) {
                throw ActingError.invalidAction("the wait is out of range")
            }
        case .key, .openApp, .quitApp:
            break
        }
    }

    private func validate(_ point: ScreenPoint) throws {
        guard point.x.isFinite, point.y.isFinite else {
            throw ActingError.invalidAction("the position is not a number")
        }
        guard surroundings.isOnDisplay(point) else {
            throw ActingError.invalidAction("the position is not on a display")
        }
    }

    private static func validate(_ text: String) throws {
        if text.count > TaskLimits.maxTypedCharacters { throw ActingError.invalidAction("the text is too long") }
        var movedFocus = false
        for character in text {
            // Return and Tab can move to a field nobody has checked, such as a password field.
            if movedFocus { throw ActingError.invalidAction("text after a line break or tab must be a new action") }
            if isLineBreak(character) || character == "\t" {
                movedFocus = true
                continue
            }
            if character.unicodeScalars.contains(where: isForbidden) {
                throw ActingError.invalidAction("the text holds control characters")
            }
            if character.utf16.count > longestCharacter {
                throw ActingError.invalidAction("the text holds a character that is too long")
            }
        }
    }

    /// Characters that act as keys, as line breaks nobody notices, or that hide what the text says.
    private static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .privateUse: return true
        default: break
        }
        // Direction overrides and isolates.
        return (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }

    private static func isLineBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r" || character == "\r\n"
    }

    // MARK: Actions. Each release is made before its press is sent, so it cannot fail.

    private func click(at point: ScreenPoint, button: MouseButton, count: Int, run: Run) async throws {
        let move = try poster.prepare(.mouseMoved(to: point))
        try await mouseCheckpoint(at: point, run)
        move.post()
        for clickState in 1...count {
            let down = try poster.prepare(.mouseDown(button: button, at: point, clickState: clickState))
            let up = try poster.prepare(.mouseUp(button: button, at: point, clickState: clickState))
            await settle()
            try await mouseCheckpoint(at: point, run)
            down.post()
            defer { up.post() }
            await settle()
        }
    }

    private func type(_ text: String, run: Run) async throws {
        let target = await surroundings.keyTarget()
        for character in text {
            let down: SyntheticEvent
            let up: SyntheticEvent
            if Self.isLineBreak(character) || character == "\t" {
                let code = character == "\t" ? FixedKeyCodes.tab : FixedKeyCodes.returnKey
                down = .key(code: code, down: true, modifiers: [])
                up = .key(code: code, down: false, modifiers: [])
            } else {
                down = .text(String(character), down: true)
                up = .text(String(character), down: false)
            }
            let pair = [try poster.prepare(down), try poster.prepare(up)]
            try await keyboardCheckpoint(target, run)
            for event in pair { event.post() }
            await settle()
        }
    }

    private func resolve(_ stroke: KeyStroke) async throws -> (code: UInt16, modifiers: Set<KeyModifier>) {
        if let code = FixedKeyCodes.named[stroke.key] { return (code, stroke.modifiers) }
        // Only what the contract allows: one lowercase character. A control character would be Return under another
        // name, and the safety check would not know it.
        guard stroke.key.count == 1, stroke.key == stroke.key.lowercased(),
              !stroke.key.unicodeScalars.contains(where: Self.isForbidden),
              let match = try await layout.find(stroke.key, modifiers: stroke.modifiers)
        else { throw ActingError.unsupportedKey(stroke.key) }
        return (match.code, match.needsShift ? stroke.modifiers.union([.shift]) : stroke.modifiers)
    }

    private func press(_ stroke: KeyStroke, run: Run) async throws {
        let target = await surroundings.keyTarget()
        let (code, modifiers) = try await resolve(stroke)

        var presses: [PreparedEvent] = []
        var releases: [PreparedEvent] = []
        var held: Set<KeyModifier> = []
        for entry in FixedKeyCodes.modifiers where modifiers.contains(entry.modifier) {
            releases.append(try poster.prepare(.key(code: entry.code, down: false, modifiers: held)))
            held.insert(entry.modifier)
            presses.append(try poster.prepare(.key(code: entry.code, down: true, modifiers: held)))
        }
        presses.append(try poster.prepare(.key(code: code, down: true, modifiers: held)))
        releases.append(try poster.prepare(.key(code: code, down: false, modifiers: held)))

        var pressed = 0
        defer {
            for release in releases.prefix(pressed).reversed() { release.post() }
        }
        for press in presses {
            try await keyboardCheckpoint(target, run)
            press.post()
            pressed += 1
            await settle()
        }
    }

    private func scroll(_ direction: ScrollDirection, amount: Int, at point: ScreenPoint?, run: Run) async throws {
        if let point {
            let move = try poster.prepare(.mouseMoved(to: point))
            try await mouseCheckpoint(at: point, run)
            move.post()
            await settle()
        }
        let lines = Self.linesPerScrollStep
        let vertical = direction == .up ? lines : (direction == .down ? -lines : 0)
        let horizontal = direction == .left ? lines : (direction == .right ? -lines : 0)
        for _ in 0..<amount {
            let step = try poster.prepare(.scroll(vertical: vertical, horizontal: horizontal))
            try await mouseCheckpoint(at: point, run)
            step.post()
            await settle()
        }
    }

    // MARK: Practice mode

    private func record(_ action: ResolvedAction) {
        let entry = PracticeEntry(action: action, summary: Self.summary(of: action))
        state.withLock {
            $0.log.append(entry)
            if $0.log.count > Self.practiceLogLimit { $0.log.removeFirst() }
        }
        onPractice?(entry)
    }

    static func summary(of action: ResolvedAction) -> String {
        switch action {
        case .click(let point, let button, let count):
            let kind = count == 2 ? "double-click" : "click"
            return "Would \(button.rawValue) \(kind) at (\(point.x), \(point.y))"
        case .type(let text):
            return "Would type \"\(text)\""
        case .key(let stroke):
            let held = FixedKeyCodes.modifiers.filter { stroke.modifiers.contains($0.modifier) }
            return "Would press " + (held.map { $0.modifier.rawValue } + [stroke.key]).joined(separator: "+")
        case .scroll(let direction, let amount, let point):
            let place = point.map { " at (\($0.x), \($0.y))" } ?? ""
            return "Would scroll \(direction.rawValue) \(amount)" + place
        case .openApp(let name):
            return "Would open \(name)"
        case .quitApp(let name):
            return "Would quit \(name)"
        case .wait(let seconds):
            return "Would wait \(seconds) seconds"
        }
    }
}

/// Acts for one part of a task: from a `begin` to the next stop, pause or `begin`.
private final class BoundInput: InputPerforming {
    private let performer: InputPerformer
    private let pass: StopGate.Pass

    init(performer: InputPerformer, pass: StopGate.Pass) {
        self.performer = performer
        self.pass = pass
    }

    func perform(_ action: ResolvedAction) async throws {
        try await performer.perform(action, pass: pass)
    }
}
