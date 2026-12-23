import Foundation

nonisolated struct TimeoutError: LocalizedError {
    var errorDescription: String? { "timed out" }
}

/// Races `operation` against a deadline in a task group. A cancel of the caller
/// reaches the operation, and a deadline throws `TimeoutError` (never the
/// `CancellationError` or `URLError(.cancelled)` of the canceled operation).
/// Returns only after the operation stops, so the operation must honor
/// cancellation.
nonisolated func withTimeout<T: Sendable>(seconds: Double, operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            throw TimeoutError()
        }
        defer {
            group.cancelAll()
        }
        return try await group.next()!
    }
}

/// Unlike `withTimeout`, returns at the deadline without waiting for the
/// operation to stop, and the operation need not be `Sendable`. The deadline
/// throws `TimeoutError`.
nonisolated func withDeadline<T: Sendable>(seconds: Double, operation: sending @escaping () async throws -> T) async throws -> T {
    let race = TimeoutRace<T>()
    let workTask = Task {
        do {
            race.finish(.success(try await operation()))
        } catch {
            race.finish(.failure(error))
        }
    }
    let timeoutTask = Task {
        do {
            let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
            try await Task.sleep(nanoseconds: nanoseconds)
            race.finish(.failure(TimeoutError()))
        } catch {
            race.finish(.failure(error))
        }
    }

    return try await withTaskCancellationHandler {
        defer {
            workTask.cancel()
            timeoutTask.cancel()
        }
        return try await race.wait()
    } onCancel: {
        workTask.cancel()
        timeoutTask.cancel()
        race.finish(.failure(CancellationError()))
    }
}

private nonisolated final class TimeoutRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var result: Result<T, Error>?

    func finish(_ result: Result<T, Error>) {
        var continuationToResume: CheckedContinuation<T, Error>?

        lock.lock()
        if self.result == nil {
            self.result = result
            continuationToResume = continuation
            continuation = nil
        }
        lock.unlock()

        continuationToResume?.resume(with: result)
    }

    func wait() async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            var resultToResume: Result<T, Error>?

            lock.lock()
            if let result {
                resultToResume = result
            } else {
                self.continuation = continuation
            }
            lock.unlock()

            if let resultToResume {
                continuation.resume(with: resultToResume)
            }
        }
    }
}
