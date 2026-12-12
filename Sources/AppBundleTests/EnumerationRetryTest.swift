@testable import AppBundle
import Testing
import XCTest

// Upstream PR #2326: retry the refresh when an app didn't answer the window enumeration in time
final class EnumerationRetryTest: XCTestCase {
    func testBackoffDoublesAndCapsAtThirtySeconds() {
        assertEquals((0 ..< 8).map { enumerationRetryDelaySeconds(attempt: $0) }, [1, 2, 4, 8, 16, 30, 30, 30])
    }

    func testEmptyRefreshResultIsComplete() {
        assertFalse(MacAppRefreshResult.empty.incomplete)
    }

    /// An app is hung. Each session costs seconds (its window list and every read of its windows time out), longer
    /// than the first retry delays. Sessions must still complete, and the app must be asked less and less often
    func testHungAppLetsSessionsCompleteAndBacksOff() throws {
        let hung = RefreshRetryCause.app(1)
        let start = ContinuousClock.now

        // A retry that comes due during a session waits for it instead of cancelling it
        var state = RefreshRetryState()
        var now = start
        var delays: [Duration] = []
        for _ in 0 ..< 7 {
            state.sessionStarted()
            let due = try XCTUnwrap(state.requested(hung, now: now))
            delays.append(due - now)
            let sessionEnd = now + .seconds(3)
            if due < sessionEnd {
                XCTAssertFalse(state.retryFired(), "The retry would cancel the running session")
                XCTAssertTrue(state.sessionEnded(completed: true)) // Then the retry runs
                now = sessionEnd
            } else {
                XCTAssertFalse(state.sessionEnded(completed: true))
                XCTAssertTrue(state.retryFired())
                now = due
            }
        }
        assertEquals(delays, [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })

        // The same while events of other apps keep cancelling the sessions: the hung app still backs off
        state = RefreshRetryState()
        now = start
        delays = []
        for _ in 0 ..< 6 {
            state.sessionStarted()
            let due = try XCTUnwrap(state.requested(hung, now: now))
            delays.append(due - now)
            XCTAssertFalse(state.sessionEnded(completed: false))
            XCTAssertTrue(state.retryFired())
            now = due
        }
        assertEquals(delays, [1, 2, 4, 8, 16, 30].map { Duration.seconds($0) })
    }

    /// A stuck window has backed off to 30 seconds. A new timeout in another app is still retried after 1
    func testTransientCauseIsNotDelayedByAPersistentOne() throws {
        var state = RefreshRetryState()
        var now = ContinuousClock.now
        let stuck = RefreshRetryCause.window(1)
        for _ in 0 ..< 6 {
            now = try XCTUnwrap(state.requested(stuck, now: now))
            XCTAssertTrue(state.retryFired())
        }
        let stuckDue = try XCTUnwrap(state.requested(stuck, now: now))
        assertEquals(stuckDue - now, .seconds(30))
        let transientDue = try XCTUnwrap(state.requested(.app(42), now: now)) // Earlier: the timer is re-armed
        assertEquals(transientDue - now, .seconds(1))
        XCTAssertNil(state.requested(stuck, now: now)) // Already due earlier
    }

    func testResolvedCauseStartsAfresh() throws {
        var state = RefreshRetryState()
        let now = ContinuousClock.now
        let cause = RefreshRetryCause.nativeWindow(1, 7)
        state.sessionStarted()
        _ = state.requested(cause, now: now)
        XCTAssertFalse(state.sessionEnded(completed: true))
        XCTAssertTrue(state.retryFired())
        // The retry's session completes without seeing the cause again: it is resolved
        state.sessionStarted()
        XCTAssertFalse(state.sessionEnded(completed: true))
        assertEquals(try XCTUnwrap(state.requested(cause, now: now)) - now, .seconds(1))
    }

    func testRetryWantedDuringOverlappingSessionsRunsAfterTheLastEnds() {
        var state = RefreshRetryState()
        state.sessionStarted()
        _ = state.requested(.app(1), now: .now)
        XCTAssertFalse(state.retryFired())
        state.sessionStarted() // An event's session starts while the first is being cancelled
        XCTAssertFalse(state.sessionEnded(completed: false))
        XCTAssertTrue(state.sessionEnded(completed: true))
        XCTAssertFalse(state.sessionEnded(completed: true)) // Once
    }

    func testResolvedTimeoutDoesNotReturnToBackoffAfterItsOldTimerFires() throws {
        var retries = RefreshRetryState()
        let start = ContinuousClock.now
        let cause = RefreshRetryCause.app(123)
        retries.sessionStarted()
        let deadline = try XCTUnwrap(retries.requested(cause, now: start))
        XCTAssertFalse(retries.sessionEnded(completed: true))
        // A normal event refreshed the app successfully before the retry was due.
        retries.sessionStarted()
        XCTAssertFalse(retries.sessionEnded(completed: true))
        XCTAssertFalse(retries.retryFired())
        // The next timeout is a new incident, so its delay should be one second.
        retries.sessionStarted()
        let newTime = deadline + .milliseconds(5)
        XCTAssertEqual(try XCTUnwrap(retries.requested(cause, now: newTime)) - newTime, .seconds(1))
    }

    func testOnlyStillPendingCausesAccumulateRetries() throws {
        var state = RefreshRetryState()
        let now = ContinuousClock.now
        let resolved = RefreshRetryCause.app(7)
        let stuck = RefreshRetryCause.app(8)
        state.sessionStarted()
        let due = try XCTUnwrap(state.requested(resolved, now: now))
        XCTAssertNil(state.requested(stuck, now: now))
        XCTAssertFalse(state.sessionEnded(completed: true))
        state.sessionStarted()
        XCTAssertNil(state.requested(stuck, now: now))
        XCTAssertFalse(state.sessionEnded(completed: true))
        XCTAssertTrue(state.retryFired())
        XCTAssertEqual(try XCTUnwrap(state.requested(stuck, now: due)) - due, .seconds(2))
        XCTAssertEqual(try XCTUnwrap(state.requested(resolved, now: due)) - due, .seconds(1))
    }

    func testCancelledSessionCannotRetireOutstandingRetry() {
        var state = RefreshRetryState()
        state.sessionStarted()
        XCTAssertNotNil(state.requested(.app(7), now: .now))
        XCTAssertFalse(state.sessionEnded(completed: true))
        state.sessionStarted()
        XCTAssertFalse(state.sessionEnded(completed: false))
        XCTAssertTrue(state.retryFired())
    }
}
