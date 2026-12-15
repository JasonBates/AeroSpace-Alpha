@testable import AppBundle
import AppKit
import Testing
import XCTest

// https://github.com/nikitabobko/AeroSpace/issues/1216 (upstream PR #2317), combined with the native-tab
// retirement from upstream PR #2225
final class UnresponsiveAppWindowsTest: XCTestCase {
    func testRespondingWindowIsAlive() {
        var isAppUnresponsive = false
        XCTAssertTrue(isAlive(.res(1), windowStillExists: false, &isAppUnresponsive))
        XCTAssertFalse(isAppUnresponsive)
    }

    func testClosedWindowIsDead() {
        var isAppUnresponsive = false
        XCTAssertFalse(isAlive(.res(nil), windowStillExists: true, &isAppUnresponsive))
        XCTAssertFalse(isAlive(.res(nil), windowStillExists: nil, &isAppUnresponsive))
        XCTAssertFalse(isAppUnresponsive)
    }

    func testTimedOutWindowThatStillExistsIsKeptEvenWhenOffScreen() {
        var isAppUnresponsive = false
        XCTAssertTrue(isAlive(.timeout, windowStillExists: true, &isAppUnresponsive))
        XCTAssertTrue(isAppUnresponsive)
    }

    func testTimedOutWindowAbsentFromWindowServerIsDead() {
        var isAppUnresponsive = false
        XCTAssertFalse(isAlive(.timeout, windowStillExists: false, &isAppUnresponsive))
        XCTAssertTrue(isAppUnresponsive)
    }

    // Upstream ee3ef3f2 (AX timeout 2/n) keeps every window whose AX read timed out. The fork asks the
    // WindowServer instead; when that can't answer either, nothing is known, so the window must be kept
    func testTimedOutWindowIsKeptWhenWindowServerCannotAnswer() {
        var isAppUnresponsive = false
        XCTAssertTrue(isAlive(.timeout, windowStillExists: nil, &isAppUnresponsive))
        XCTAssertTrue(isAppUnresponsive)
        // The rest of the app's windows skip AX and get the same answer
        XCTAssertTrue(isAlive(.res(nil), windowStillExists: nil, &isAppUnresponsive))
    }

    func testNoMoreAxRequestsOnceTheAppTimedOut() {
        var isAppUnresponsive = true
        var axRequests = 0
        let alive = isTrackedWindowAlive(
            isAppUnresponsive: &isAppUnresponsive,
            containingWindowId: { axRequests += 1; return .res(1) },
            windowStillExists: { true },
        )
        XCTAssertTrue(alive)
        assertEquals(axRequests, 0)
    }

    func testIncompleteEnumerationPreservesVisibleAndInvisibleStatuses() {
        XCTAssertEqual(retainedWindowLifeStatus(previously: .alive, isEnumerated: false, incomplete: true), .alive)
        XCTAssertEqual(retainedWindowLifeStatus(previously: .invisible, isEnumerated: false, incomplete: true), .invisible)
        XCTAssertEqual(retainedWindowLifeStatus(previously: nil, isEnumerated: true, incomplete: true), .alive)
    }

    func testCompleteEnumerationCanMakeWindowInvisible() {
        XCTAssertEqual(retainedWindowLifeStatus(previously: .alive, isEnumerated: false, incomplete: false), .invisible)
    }
}

private func isAlive(_ windowId: ResOrTimeout<CGWindowID?>, windowStillExists: Bool?, _ isAppUnresponsive: inout Bool) -> Bool {
    isTrackedWindowAlive(
        isAppUnresponsive: &isAppUnresponsive,
        containingWindowId: { windowId },
        windowStillExists: { windowStillExists },
    )
}
