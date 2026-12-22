import Foundation

/// Hands reply lines to one reader. Unlike a plain stream buffer, cancelling drops lines not yet read,
/// so no command is run after a stop.
final class LineQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var ending: Result<String?, Error>?
    private var waiter: CheckedContinuation<String?, Error>?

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
    func finish(_ error: Error? = nil) {
        end(error, dropLines: false)
    }

    /// Ends the queue now and drops unread lines, even if it had already finished.
    func cancel() {
        end(CancellationError(), dropLines: true)
    }

    private func end(_ error: Error?, dropLines: Bool) {
        let result: Result<String?, Error>
        if let error {
            result = .failure(error)
        } else {
            result = .success(nil)
        }
        let waiting: CheckedContinuation<String?, Error>? = lock.withLock {
            if dropLines && !lines.isEmpty {
                lines.removeAll()
                ending = result
            }
            if ending == nil { ending = result }
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: result)
    }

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

    /// A stream over the queue. `onAbandon` runs if the reading task is cancelled or the stream is dropped.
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
