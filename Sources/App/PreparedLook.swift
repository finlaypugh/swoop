import SwoopSeeing
import SwoopShared

/// The front window as read while the user was speaking.
struct PreparedLook: Sendable {
    /// How long it stays usable.
    static let maxAge = Duration.seconds(2)

    var snapshot: ScreenSnapshot
    var stamp: WindowStamp
    var taken: ContinuousClock.Instant
}

/// Getting ready during speech, so that the first request leaves at once. Everything here stays on the Mac: nothing
/// is sent, and the gate still reads the screen again before anything is done.
extension TaskCoordinator {
    func prepareLook(_ listening: Listening) {
        guard let stamped = screen as? any WindowStamping else { return }
        let earlier = listening.look
        let finishing = cleanup
        let now = self.now
        listening.look = Task { [weak self, weak listening] in
            _ = await earlier?.value
            await finishing?.value
            guard !Task.isCancelled else { return nil }
            let taken = now()
            guard let stamp = await stamped.windowStamp() else { return nil }
            let snapshot = await stamped.snapshot()
            guard !Task.isCancelled, await stamped.windowStamp() == stamp else { return nil }
            // Asked again after the last wait: the task may have been stopped meanwhile.
            if ImageNeed.isNeeded(for: snapshot), !Task.isCancelled, let self, let listening, listening.warming == nil,
               !listening.isLookDropped, !listening.isStopped {
                // The picture is thrown away. The capture it starts gives the real one sooner.
                listening.warming = Task { [screen = self.screen] in _ = try? await screen.image() }
            }
            return PreparedLook(snapshot: snapshot, stamp: stamp, taken: taken)
        }
    }

    /// For a recording that came to nothing: ends the reading and any capture.
    func dropLook(_ listening: Listening) {
        guard listening.look != nil || listening.warming != nil else { return }
        let looking = cancelLook(listening)
        let earlier = cleanup
        let screen = self.screen
        cleanup = Task {
            await earlier?.value
            await looking.value
            await screen.stop()
        }
    }

    /// Cancels the reading and the capture at once. The task returned ends when both have. They stay where they are, so
    /// that a later stop waits for them too.
    func cancelLook(_ listening: Listening?) -> Task<Void, Never> {
        listening?.isLookDropped = true
        let look = listening?.look
        let warming = listening?.warming
        look?.cancel()
        warming?.cancel()
        return Task {
            _ = await look?.value
            await warming?.value
        }
    }

    /// The reading for a task's first request: only when nothing has been done since, it is recent, and the same
    /// window is still in front. Nil to read again.
    func preparedSnapshot(for run: Run) async -> ScreenSnapshot? {
        guard run.rounds == 1, run.steps.isEmpty, let early = run.early, early.tried.isEmpty, !early.isInterrupted,
              let pending = early.look else { return nil }
        guard let stamped = screen as? any WindowStamping, let look = await pending.value,
              look.taken.duration(to: now()) <= PreparedLook.maxAge,
              await stamped.windowStamp() == look.stamp else { return nil }
        return look.snapshot
    }
}
