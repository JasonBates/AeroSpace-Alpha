@testable import AppBundle
import XCTest

final class WindowEnumerationStateTest: XCTestCase {
    private var state = WindowEnumerationState()

    @discardableResult
    private func refresh(
        _ observed: [UInt32: WindowLifeStatus],
        incomplete: Bool = false,
        fingerprintPending: Set<UInt32> = [],
        nativeTabs: Bool = true,
        canRemap: Bool = true,
    ) -> (windows: [UInt32: WindowLifeStatus], swap: (background: UInt32, frontmost: UInt32)?) {
        var windows = observed
        let pending = state.pendingFocus
        let swap = state.record(
            &windows,
            pendingAtStart: pending,
            incomplete: incomplete,
            fingerprintPending: fingerprintPending,
            nativeTabs: nativeTabs,
            mouseDown: false,
        ) { _, _ in canRemap }
        return (windows, swap)
    }

    func testTimeoutRetainsVisibilityWhenNativeTabsAreDisabled() {
        refresh([1: .alive, 2: .invisible], nativeTabs: false)
        refresh([:], incomplete: true, nativeTabs: false)
        XCTAssertEqual(retainedWindowLifeStatus(previously: state.lastStatuses[1], isEnumerated: false, incomplete: true), .alive)
        XCTAssertEqual(retainedWindowLifeStatus(previously: state.lastStatuses[2], isEnumerated: false, incomplete: true), .invisible)
        XCTAssertNil(refresh([1: .invisible, 2: .alive], nativeTabs: false).swap)
        XCTAssertEqual(state.lastStatuses[2], .alive)
    }

    func testFocusedTabClosedBeforeEnumerationDoesNotBlockOtherWindows() {
        state.pendingFocus = 2
        refresh([2: .invisible])
        XCTAssertEqual(state.pendingFocus, 2)
        refresh([:], incomplete: true)
        XCTAssertEqual(state.pendingFocus, 2)
        refresh([3: .alive])
        XCTAssertNil(state.pendingFocus)
        XCTAssertTrue(shouldRegisterFocusedWindow(lifeStatus: state.lastStatuses[3], incomplete: state.pendingFocus != nil))
    }

    func testLateTabAfterTimeoutKeepsUnrelatedWindowAndRespectsOptOut() {
        for enabled in [false, true] {
            state = WindowEnumerationState()
            refresh([1: .alive, 3: .alive], nativeTabs: enabled)
            state.pendingFocus = 2
            let pending = refresh([1: .invisible, 2: .invisible, 3: .alive], nativeTabs: enabled)
            XCTAssertNil(pending.swap)
            XCTAssertNil(refresh([:], incomplete: true, nativeTabs: enabled).swap)
            XCTAssertEqual(state.pendingFocus, 2)
            XCTAssertEqual(state.lastStatuses[3], .alive)

            let result = refresh([1: .invisible, 2: .alive, 3: .alive], nativeTabs: enabled)
            XCTAssertNil(state.pendingFocus)
            XCTAssertEqual(result.windows[2], .alive)
            XCTAssertEqual(result.windows[3], .alive)
            if enabled {
                XCTAssertEqual(result.swap?.background, 1)
                XCTAssertEqual(result.swap?.frontmost, 2)
            } else {
                XCTAssertNil(result.swap)
            }
        }
    }

    func testLateFocusedTabRemapsAfterBothWindowsWereInvisible() {
        refresh([1: .alive])
        state.pendingFocus = 2
        XCTAssertNil(refresh([1: .invisible, 2: .invisible]).swap)
        XCTAssertEqual(state.pendingFocus, 2)
        let result = refresh([1: .invisible, 2: .alive])
        XCTAssertNil(state.pendingFocus)
        XCTAssertEqual(result.swap?.background, 1)
        XCTAssertEqual(result.swap?.frontmost, 2)
    }

    func testEarlierSnapshotCannotClearNewFocusOrMistakeFingerprintTimeoutForClosure() {
        state.pendingFocus = 2
        var windows: [UInt32: WindowLifeStatus] = [:]
        _ = state.record(&windows, pendingAtStart: nil, incomplete: false, fingerprintPending: [], nativeTabs: true, mouseDown: false) { _, _ in true }
        XCTAssertEqual(state.pendingFocus, 2)
        refresh([:], fingerprintPending: [2])
        XCTAssertEqual(state.pendingFocus, 2)
    }

    func testPendingFingerprintDefersOnlyThePossibleReplacementUntilRetry() {
        refresh([1: .alive, 4: .alive])
        let observed: [UInt32: WindowLifeStatus] = [1: .invisible, 2: .alive, 4: .alive]
        let pending = refresh(observed, fingerprintPending: [3])
        XCTAssertNil(pending.swap)
        XCTAssertNil(pending.windows[2])
        XCTAssertEqual(pending.windows[4], .alive)
        let retry = refresh(observed)
        XCTAssertEqual(retry.swap?.background, 1)
        XCTAssertEqual(retry.swap?.frontmost, 2)
    }

    func testPendingFingerprintDoesNotDelayIndependentWindows() {
        refresh([1: .alive])
        let observed: [UInt32: WindowLifeStatus] = [1: .invisible, 2: .alive]
        XCTAssertEqual(refresh(observed, fingerprintPending: [3], canRemap: false).windows, observed)
        XCTAssertEqual(refresh([1: .alive, 4: .alive], fingerprintPending: [3]).windows[4], .alive)
    }
}
