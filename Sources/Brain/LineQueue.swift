import Foundation

/// Hands reply lines to one reader. Unlike a plain stream buffer, a failure or a cancel drops the lines not yet read,
/// so nothing more is run after a stop or a broken reply. A line the reader has already taken cannot be recalled.
///
/// The reader is only ever woken after the lock is released, and callers must not hold a lock of their own when they
/// call `push`, `finish`, `fail` or `cancel`: waking a task can wait for a cancellation that is in progress.
final class LineQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var ending: Result<String?, Error>?
    private var waiter: CheckedContinuation<String?, Error>?

    /// True once the queue has finished, failed or been cancelled.
    var hasEnded: Bool { lock.withLock { ending != nil } }

    /// Adds a line. Ignored after the end.
    func push(_ line: String) {
        let waiting: CheckedContinuation<String?, Error>? = lock.withLock {
            guard ending == nil else { return nil }
            guard let waiter else {
                lines.append(line)
                return nil
            }
            self.waiter = nil
            return waiter
        }
        waiting?.resume(returning: line)
    }

    /// Ends the queue once the lines already in it have been read.
    func finish() {
        let waiting: CheckedContinuation<String?, Error>? = lock.withLock {
            guard ending == nil else { return nil }
            ending = .success(nil)
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(returning: nil)
    }

    /// Ends the queue with an error and drops unread lines.
    func fail(_ error: Error) {
        cut(error, evenIfEnded: false)?()
    }

    /// Ends the queue now and drops unread lines, even if the reply was complete.
    func cancel() {
        cut(CancellationError(), evenIfEnded: true)?()
    }

    /// Ends the queue and drops unread lines, without waking the reader. Returns the work that wakes it, to be run after
    /// every lock is released. Nil if the reader had already been given everything, or a failure came too late.
    func cut(_ error: Error, evenIfEnded: Bool) -> (@Sendable () -> Void)? {
        lock.withLock {
            guard ending == nil || (evenIfEnded && !lines.isEmpty) else { return nil }
            lines.removeAll()
            ending = .failure(error)
            let waiting = waiter
            waiter = nil
            return { waiting?.resume(throwing: error) }
        }
    }

    /// True while the reader is waiting for a line.
    var isAwaited: Bool { lock.withLock { waiter != nil } }

    /// The next line, or nil at the end.
    func next() async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<String?, Error>? = lock.withLock {
                if !lines.isEmpty { return .success(lines.removeFirst()) }
                if let ending { return ending }
                // Only one reader is supported; a second one gets the end.
                if waiter != nil { return .success(nil) }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    /// A stream over the queue. `onAbandon` runs, possibly more than once, if the reading task is cancelled or the
    /// stream is dropped. It must not block.
    func stream(onAbandon: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        let guardian = AbandonGuard(action: onAbandon)
        return AsyncThrowingStream(unfolding: {
            try await withTaskCancellationHandler {
                try await self.next()
            } onCancel: {
                guardian.action()
            }
        })
    }
}

/// Runs an action when it is released.
private final class AbandonGuard: Sendable {
    let action: @Sendable () -> Void

    init(action: @escaping @Sendable () -> Void) {
        self.action = action
    }

    deinit {
        action()
    }
}
