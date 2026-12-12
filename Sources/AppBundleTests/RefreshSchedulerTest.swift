@testable import AppBundle
import XCTest

@MainActor
final class RefreshSchedulerTest: XCTestCase {
    func testEventBurstWaitsForCleanupAndRunsOnlyTheLatestEvent() async {
        let scheduler = RefreshScheduler()
        var trace: [Int] = []
        scheduler.schedule(.event) {
            trace.append(0)
            for index in 1 ... 100 {
                scheduler.schedule(.event) { trace.append(index) }
            }
            scheduler.schedule(.retry) { XCTFail("A retry replaced a pending event") }
            XCTAssertTrue(Task.isCancelled)
            await Task.yield()
            trace.append(-1)
        }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(trace, [0, -1, 100])
    }

    func testRetriesShareOneSuccessorWithoutInterruptingLayout() async {
        let scheduler = RefreshScheduler()
        var trace: [String] = []
        scheduler.schedule(.event) {
            for _ in 0 ..< 100 {
                scheduler.schedule(.retry) { trace.append("retry") }
            }
            await Task.yield()
            XCTAssertFalse(Task.isCancelled)
            trace.append("layout")
        }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(trace, ["layout", "retry"])
    }

    func testSupersededBeforeStartDoesNotTouchTheTree() async {
        let scheduler = RefreshScheduler()
        var calls = 0
        scheduler.schedule(.event) { XCTFail("Superseded refresh ran") }
        scheduler.schedule(.event) { calls += 1 }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(calls, 1)
    }
}
