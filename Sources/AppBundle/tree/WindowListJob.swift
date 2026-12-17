import Common
import Foundation
import os

/// A cancelled background refresh can stop waiting for AXWindows. The AX call
/// itself stays on its app's serial worker. Only the local copy of the inventory
/// may be touched before beginChanges() claims ownership of the result.
final class WindowListJob<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, any Error>?
        var reading: Bool
    }

    private let state: OSAllocatedUnfairLock<State>
    private let job = RunLoopJob(.cancellable)

    init(interruptible: Bool) {
        state = OSAllocatedUnfairLock(initialState: State(reading: interruptible))
    }

    func run(
        on thread: Thread,
        _ body: @Sendable @escaping (RunLoopJob) throws -> Value,
    ) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let start = state.withLock { state in
                    guard !job.isCancelled else { return false }
                    state.continuation = continuation
                    return true
                }
                guard start else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                thread.runInLoopAsync(job: job, autoCheckCancelled: false) { [self] job in
                    let result = Result {
                        try job.checkCancellation()
                        return try body(job)
                    }
                    takeContinuation(cancelling: false)?.resume(with: result)
                }
            }
        } onCancel: {
            self.takeContinuation(cancelling: true)?.resume(throwing: CancellationError())
        }
    }

    /// Never release the session early during subscription changes or publication.
    func beginChanges() throws {
        try state.withLock { state in
            try job.checkCancellation()
            state.reading = false
        }
    }

    private func takeContinuation(cancelling: Bool) -> CheckedContinuation<Value, any Error>? {
        state.withLock { state in
            if cancelling {
                job.cancel()
                guard state.reading else { return nil }
            }
            defer { state.continuation = nil }
            return state.continuation
        }
    }
}
