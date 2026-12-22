import Foundation
import os
import SwoopShared
import XCTest
@testable import SwoopActing

/// Records events instead of sending them.
final class RecordingPoster: EventPosting {
    private let box = OSAllocatedUnfairLock(initialState: [SyntheticEvent]())
    private let onPost: @Sendable (Int) -> Void
    private let isBroken: @Sendable (SyntheticEvent) -> Bool
    private let isAllowed: Bool

    /// `onPost` is told how many events have been posted so far. A broken event cannot be made.
    init(
        isAllowed: Bool = true,
        isBroken: @escaping @Sendable (SyntheticEvent) -> Bool = { _ in false },
        onPost: @escaping @Sendable (Int) -> Void = { _ in }
    ) {
        self.isAllowed = isAllowed
        self.isBroken = isBroken
        self.onPost = onPost
    }

    var events: [SyntheticEvent] { box.withLock { $0 } }

    func checkAccess() throws {
        if !isAllowed { throw ActingError.inputNotAllowed }
    }

    func prepare(_ event: SyntheticEvent) throws -> PreparedEvent {
        if isBroken(event) { throw ActingError.eventUnavailable }
        return PreparedEvent { self.record(event) }
    }

    private func record(_ event: SyntheticEvent) {
        let count = box.withLock { events -> Int in
            events.append(event)
            return events.count
        }
        onPost(count)
    }
}

final class RecordingApps: AppControlling {
    private let box = OSAllocatedUnfairLock(initialState: [String]())

    var calls: [String] { box.withLock { $0 } }

    func open(
        named name: String, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws {
        try start()
        box.withLock { $0.append("open " + name) }
        if name == "Broken" { throw ActingError.appRefused(name) }
    }

    func quit(
        named name: String, start: @escaping @Sendable () throws -> Void, check: @escaping @Sendable () throws -> Void
    ) async throws {
        try start()
        box.withLock { $0.append("quit " + name) }
    }
}

/// A few keys of a US keyboard.
struct FakeLayout: KeyLayoutResolving {
    func find(_ character: String, modifiers: Set<KeyModifier>) async throws -> KeyMatch? {
        if character == "?" { return KeyMatch(code: 44, needsShift: true) }
        // Only there while Command is held, and then with Shift.
        if character == "1" { return modifiers == [.command] ? KeyMatch(code: 18, needsShift: true) : nil }
        let codes: [String: UInt16] = ["a": 0, "s": 1, "v": 9]
        return codes[character].map { KeyMatch(code: $0, needsShift: false) }
    }
}

let offScreen = ScreenPoint(x: 9_000, y: 9_000)

final class FakeSurroundings: Surroundings {
    private struct State: Sendable {
        var ownFrame: ScreenRect?
        var pointer = ScreenPoint(x: 3_000, y: 3_000)
        var target = KeyTarget.app(processID: 7, bundleID: "test.front")
        var place = ClickPlace.harmless
        var questions = 0
        var hook: (@Sendable (Int) -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Whether every place on screen belongs to Swoop.
    func setOwn(_ on: Bool) {
        setOwnFrame(on ? ScreenRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000) : nil)
    }

    func setOwnFrame(_ frame: ScreenRect?) { state.withLock { $0.ownFrame = frame } }
    func setPointer(_ place: ScreenPoint) { state.withLock { $0.pointer = place } }
    func setPlace(_ place: ClickPlace) { state.withLock { $0.place = place } }
    func setTarget(_ new: KeyTarget) { state.withLock { $0.target = new } }
    /// Runs while the performer waits for an answer, and is told how many questions there were so far.
    func setHook(_ hook: @escaping @Sendable (Int) -> Void) { state.withLock { $0.hook = hook } }

    func isOnDisplay(_ point: ScreenPoint) -> Bool { point.x < 5_000 }

    func isSwoop(at point: ScreenPoint?) async -> Bool {
        ask()
        return state.withLock { $0.ownFrame?.contains(point ?? $0.pointer) ?? false }
    }

    func clickPlace(at point: ScreenPoint) async -> ClickPlace {
        ask()
        return state.withLock { $0.place }
    }

    func keyTarget() async -> KeyTarget {
        ask()
        return state.withLock { $0.target }
    }

    private func ask() {
        let (hook, count) = state.withLock { state -> ((@Sendable (Int) -> Void)?, Int) in
            state.questions += 1
            return (state.hook, state.questions)
        }
        hook?(count)
    }
}

extension StopGate {
    /// Opens the gate as the user would, forgiving everything so far.
    func reset() {
        do {
            _ = try open(since: mark)
        } catch {
            XCTFail("the gate did not open: \(error)")
        }
    }
}

/// An open gate with a pretend monitor.
func openGate() -> StopGate {
    let gate = StopGate()
    _ = gate.monitoringBegan(isAlive: { true })
    gate.reset()
    return gate
}

/// A performer together with what `begin` returned.
struct BegunPerformer: Sendable {
    let base: InputPerformer
    let input: TaskInput?

    var practiceLog: [PracticeEntry] { base.practiceLog }
    func setPracticeMode(_ on: Bool) { base.setPracticeMode(on) }

    func perform(_ action: ResolvedAction) async throws {
        try await XCTUnwrap(input).perform(action)
    }
}

struct Rig {
    let gate: StopGate
    let poster: RecordingPoster
    let apps = RecordingApps()
    let surroundings = FakeSurroundings()
    let performer: BegunPerformer

    init(
        gate: StopGate = openGate(),
        practice: Bool = false,
        inputAllowed: Bool = true,
        secure: @escaping @Sendable () -> Bool = { false },
        isBroken: @escaping @Sendable (SyntheticEvent) -> Bool = { _ in false },
        sleep: @escaping @Sendable (Double) async throws -> Void = { _ in },
        onPractice: (@Sendable (PracticeEntry) -> Void)? = nil,
        onPost: @escaping @Sendable (Int) -> Void = { _ in }
    ) {
        self.gate = gate
        poster = RecordingPoster(isAllowed: inputAllowed, isBroken: isBroken, onPost: onPost)
        let base = InputPerformer(
            gate: gate, practiceMode: practice, poster: poster, apps: apps, layout: FakeLayout(),
            surroundings: surroundings, isSecureInputActive: secure, sleep: sleep, onPractice: onPractice)
        performer = BegunPerformer(base: base, input: try? base.begin(since: gate.mark))
    }

    /// Runs in its own task so a test can cancel from inside `onPost`.
    func performInTask(_ action: ResolvedAction) async -> Error? {
        let performer = self.performer
        let task = Task { () -> Error? in
            do {
                try await performer.perform(action)
                return nil
            } catch {
                return error
            }
        }
        return await task.value
    }
}

/// Cancels the task that is posting.
func cancelCurrentTask() {
    withUnsafeCurrentTask { $0?.cancel() }
}

let point = ScreenPoint(x: 10, y: 20)

let everyAction: [ResolvedAction] = [
    .click(at: point, button: .left, count: 1),
    .click(at: point, button: .right, count: 2),
    .type(text: "hi\n"),
    .key(KeyStroke(key: "s", modifiers: [.command])),
    .scroll(direction: .down, amount: 2, at: point),
    .openApp(name: "Notes"),
    .quitApp(name: "Notes"),
    .wait(seconds: 0.2),
]

func escape(at time: Double, tag: Int64 = 0, isRepeat: Bool = false) -> InterruptEvent {
    InterruptEvent(kind: .keyDown(code: 53, modifiers: [], isRepeat: isRepeat), time: time, tag: tag)
}
