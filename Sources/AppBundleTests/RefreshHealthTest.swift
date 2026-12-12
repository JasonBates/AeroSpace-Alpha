@testable import AppBundle
import Common
import XCTest

final class RefreshHealthTest: XCTestCase {
    func testCountsRequestsAndCoalescedBatchesSeparately() {
        var state = RefreshRetryState()
        let start = ContinuousClock.now
        state.sessionStarted()
        XCTAssertNotNil(state.requested(.app(123), now: start))
        XCTAssertNil(state.requested(.app(123), now: start))
        XCTAssertNil(state.requested(.window(456), now: start))
        XCTAssertNil(state.requested(.nativeWindow(123, 789), now: start))
        XCTAssertFalse(state.retryFired())
        XCTAssertTrue(state.sessionEnded(completed: false))
        state.sessionStarted()
        XCTAssertFalse(state.sessionEnded(completed: true))
        XCTAssertFalse(state.retryFired())
        XCTAssertEqual(state.totals, .init(
            completedRefreshes: 1,
            cancelledRefreshes: 1,
            appRetryRequests: 2,
            windowRetryRequests: 1,
            nativeTabRetryRequests: 1,
            retryBatches: 1,
        ))
    }

    @MainActor
    func testHealthIsAggregateOnlyAndRepeatable() async throws {
        setUpWorkspacesForTests()
        XCTAssertNotNil(parseCommand("debug-windows --window-id 42 --health").errorOrNil)
        let command = parseCommand("debug-windows --health").cmdOrDie
        for _ in 0 ..< 2 {
            let result = await command.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode.rawValue, 0)
            let data = Data(result.stdout.joined(separator: "\n").utf8)
            let counters = try JSONDecoder().decode([String: Int].self, from: data)
            XCTAssertEqual(Set(counters.keys), [
                "completedRefreshes", "cancelledRefreshes", "retryBatches",
                "appRetryRequests", "windowRetryRequests", "nativeTabRetryRequests",
            ])
        }
    }

    func testCrashReportIncludesActiveTabSetting() {
        XCTAssertTrue(bugPrompt("test").contains("experimentalNativeTabs: \(experimentalNativeTabs)"))
    }
}
