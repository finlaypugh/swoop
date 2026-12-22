/// Mouse, keyboard and app control for Swoop, with stop and practice controls.
///
/// How the app uses it:
/// 1. Start: make one `StopGate`, one `InputPerformer` and one `InterruptMonitor` on it, then `monitor.start`.
///    The gate is closed, and nothing can open it, until `start` has succeeded.
/// 2. New task: `let mark = gate.mark` when the user asks, cancel the old task, then
///    `input = try performer.begin(since: mark)` and act through `input`.
///    For every key press and typed text use `input.perform(action, checkedIn: snapshot.app)`, with the snapshot the
///    safety check looked at, so that the keys cannot go to another app.
/// 3. Confirm or resume: take `gate.mark` when the question or the Resume button is shown. When the user presses it,
///    `input = try performer.begin(since: mark)`. It throws `.stopped` if the user stopped in between.
/// 4. Stop: `gate.stop()` and cancel the task. Only a new task may follow.
/// 5. `.monitoringLost`: end the task, and call `monitor.start` again before the next one.
/// 6. Practice mode: a switch ends the present part of the task with `.practiceModeChanged`. Only a new `begin` acts.
///
/// After any error part of the action may have been done. Look at the screen again; never simply repeat the action.
public enum SwoopActingModule {}
