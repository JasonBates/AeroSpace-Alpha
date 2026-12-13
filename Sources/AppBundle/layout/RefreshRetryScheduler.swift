import Common
import Foundation

@MainActor let refreshRetries = RefreshRetryScheduler()
@MainActor var refreshTotals: RefreshRetryState.Totals { refreshRetries.totals }

/// Simulations collect requests without starting a refresh against the live desktop.
@MainActor var enumerationRetryRequestsForTests: [RefreshRetryCause] = []

@MainActor
func scheduleEnumerationRetry(_ cause: RefreshRetryCause) {
    if isUnitTest {
        enumerationRetryRequestsForTests.append(cause)
    } else {
        refreshRetries.request(cause)
    }
}

/// One timer for all incomplete AX reads. The state machine owns deadlines and
/// backoff. This adapter owns task cancellation and the handoff to the next session.
@MainActor
final class RefreshRetryScheduler {
    private var state = RefreshRetryState()
    private var timer: Task<Void, Never>?
    var totals: RefreshRetryState.Totals { state.totals }

    func request(_ cause: RefreshRetryCause) {
        guard let due = state.requested(cause, now: .now) else { return }
        timer?.cancel()
        timer = Task.startUnstructured { @MainActor [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            timer = nil
            if state.retryFired() { startRetry() }
        }
    }

    func sessionStarted() {
        state.sessionStarted()
    }

    func sessionEnded(completed: Bool) {
        if state.sessionEnded(completed: completed) { startRetry() }
    }

    private func startRetry() {
        guard !isUnitTest else { return }
        scheduleCancellableCompleteRefreshSession(.ax("windowsEnumerationRetry"), request: .retry)
    }
}
