@testable import AppBundle
import XCTest

// Upstream PR #2326: retry the refresh when an app didn't answer the window enumeration in time
final class EnumerationRetryTest: XCTestCase {
    func testBackoffDoublesAndCapsAtThirtySeconds() {
        assertEquals((0 ..< 8).map { enumerationRetryDelaySeconds(attempt: $0) }, [1, 2, 4, 8, 16, 30, 30, 30])
    }

    /// One window that keeps timing out backs off to 30 seconds; a new timeout elsewhere is still retried after 1
    func testPersistentCauseBacksOffWithoutDelayingATransientOne() {
        var backoff = RefreshRetryBackoff()
        let stuck = RefreshRetryCause.window(1)
        var stuckDelays: [Int] = []
        for _ in 0 ..< 6 {
            stuckDelays.append(backoff.nextDelaySeconds(for: stuck))
            backoff.refreshSessionCompleted()
        }
        assertEquals(stuckDelays, [1, 2, 4, 8, 16, 30])

        // A transient timeout in another app, while the stuck window is still there
        assertEquals(backoff.nextDelaySeconds(for: .app(42)), 1)
        assertEquals(backoff.nextDelaySeconds(for: stuck), 30)
        backoff.refreshSessionCompleted()
        // The transient cause is resolved by the next session; seen again later, it starts afresh
        assertEquals(backoff.nextDelaySeconds(for: stuck), 30)
        backoff.refreshSessionCompleted()
        assertEquals(backoff.nextDelaySeconds(for: .app(42)), 1)
    }

    func testCauseSeenTwiceInOneSessionCountsOnce() {
        var backoff = RefreshRetryBackoff()
        assertEquals(backoff.nextDelaySeconds(for: .app(1)), 1)
        assertEquals(backoff.nextDelaySeconds(for: .app(1)), 1) // getFocusedWindow and refresh in the same session
        backoff.refreshSessionCompleted()
        assertEquals(backoff.nextDelaySeconds(for: .app(1)), 2)
    }

    func testResolvedCauseStartsAfresh() {
        var backoff = RefreshRetryBackoff()
        _ = backoff.nextDelaySeconds(for: .nativeWindow(1, 7))
        backoff.refreshSessionCompleted()
        _ = backoff.nextDelaySeconds(for: .nativeWindow(1, 7))
        backoff.refreshSessionCompleted()
        backoff.refreshSessionCompleted() // A session in which the window registered
        assertEquals(backoff.nextDelaySeconds(for: .nativeWindow(1, 7)), 1)
    }

    func testEmptyRefreshResultIsComplete() {
        assertFalse(MacAppRefreshResult.empty.incomplete)
    }
}
