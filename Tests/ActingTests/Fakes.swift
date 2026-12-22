import Foundation
import os
import SwoopShared
@testable import SwoopActing

/// Records events instead of sending them.
final class RecordingPoster: EventPosting {
    private let box = OSAllocatedUnfairLock(initialState: [SyntheticEvent]())
    private let onPost: @Sendable (Int) -> Void

    /// `onPost` is told how many events have been posted so far.
    init(onPost: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.onPost = onPost
    }

    var events: [SyntheticEvent] { box.withLock { $0 } }

    func post(_ event: SyntheticEvent) throws {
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

    func open(named name: String) async throws {
        box.withLock { $0.append("open " + name) }
    }

    func quit(named name: String) async throws {
        box.withLock { $0.append("quit " + name) }
    }
}

struct FakeLayout: KeyLayoutResolving {
    func keyCode(for character: String, command: Bool) async -> UInt16? {
        ["a": 0, "s": 1, "v": 9][character]
    }
}

struct Rig {
    let gate = StopGate()
    let poster: RecordingPoster
    let apps = RecordingApps()
    let performer: InputPerformer

    init(
        practice: Bool = false,
        secure: @escaping @Sendable () -> Bool = { false },
        onPost: @escaping @Sendable (Int) -> Void = { _ in }
    ) {
        poster = RecordingPoster(onPost: onPost)
        performer = InputPerformer(
            gate: gate, practiceMode: practice, poster: poster, apps: apps, layout: FakeLayout(),
            isSecureInputActive: secure, sleep: { _ in })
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
    .type(text: "hi\n\t"),
    .key(KeyStroke(key: "s", modifiers: [.command])),
    .scroll(direction: .down, amount: 2, at: point),
    .openApp(name: "Notes"),
    .quitApp(name: "Notes"),
    .wait(seconds: 0.2),
]

func escape(at time: Double, tag: Int64 = 0, isRepeat: Bool = false) -> InterruptEvent {
    InterruptEvent(kind: .keyDown(code: 53, modifiers: [], isRepeat: isRepeat), time: time, tag: tag)
}
