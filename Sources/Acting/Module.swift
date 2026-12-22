/// Mouse, keyboard and app control for Swoop, with stop and practice controls.
///
/// How the app uses it:
/// 1. Start: make one `StopGate`, one `InputPerformer` and one `InterruptMonitor` on it, then `monitor.start`.
///    The gate is closed, and nothing can open it, until `start` has succeeded.
/// 2. New task: `let mark = gate.mark` when the user asks, cancel the old task, then
///    `input = try performer.begin(since: mark)` and act through `input`.
/// 3. Confirm or resume: take `gate.mark` when the question or the Resume button is shown. When the user presses it,
///    `input = try performer.begin(since: mark)`. It throws `.stopped` if the user stopped in between.
/// 4. Stop: `gate.stop()` and cancel the task. Only a new task may follow.
/// 5. `.monitoringLost`: end the task, and call `monitor.start` again before the next one.
public enum SwoopActingModule {}
