import Foundation

/// Runs `work`, but waits for it no longer than `seconds` and not after cancellation. Needed for system calls that
/// cannot be cancelled. If `work` still succeeds later, its result goes to `late`.
func withTimeLimit<Value: Sendable>(
    seconds: Double,
    late: @escaping @Sendable (Value) async -> Void = { _ in },
    work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let race = Race<Value>()
    Task {
        do {
            let value = try await work()
            if !race.finish(.success(value)) { await late(value) }
        } catch {
            race.finish(.failure(error))
        }
    }
    let timer = Task {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        if !Task.isCancelled { race.finish(.failure(ScreenReadingError.noFrame)) }
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { race.wait($0) }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// Hands the first of several results to one waiter.
private final class Race<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var waiter: CheckedContinuation<Value, Error>?

    func wait(_ continuation: CheckedContinuation<Value, Error>) {
        let known = lock.withLock { () -> Result<Value, Error>? in
            if result == nil { waiter = continuation }
            return result
        }
        if let known { continuation.resume(with: known) }
    }

    /// Returns false when there already was a result.
    @discardableResult
    func finish(_ new: Result<Value, Error>) -> Bool {
        let (isFirst, waiting) = lock.withLock { () -> (Bool, CheckedContinuation<Value, Error>?) in
            guard result == nil else { return (false, nil) }
            result = new
            defer { waiter = nil }
            return (true, waiter)
        }
        waiting?.resume(with: new)
        return isFirst
    }
}
