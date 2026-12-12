import Dispatch

/// Single writer, single reader. The reader only touches the result after a successful wait.
final class CompletableFuture<T: Sendable>: Sendable {
    nonisolated(unsafe) private var value: T?
    private let semaphore = DispatchSemaphore(value: 0)

    func complete(_ t: T) {
        unsafe value = t
        semaphore.signal()
    }

    func blockingGet(until deadline: DispatchTime) -> T? {
        guard semaphore.wait(timeout: deadline) == .success else { return nil }
        return unsafe value
    }
}
