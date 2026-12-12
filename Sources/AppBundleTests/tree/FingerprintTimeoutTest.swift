@testable import AppBundle
import Testing
import XCTest

/// Upstream ee90359d (AX timeout 5/n): a window whose native tab fingerprint timed out waits for a later refresh.
/// Only that window: the app's other windows are tracked, and no native tab swap is concluded meanwhile
final class FingerprintTimeoutTest: XCTestCase {
    func testTimedOutWindowDoesNotHoldBackTheAppsOtherWindows() {
        var attempted: [UInt32] = []
        var tracked: Set<UInt32> = []
        let pending = registerEnumeratedWindows([(1, "a"), (2, "b"), (3, "c")]) { id, _ in
            attempted.append(id)
            if id == 2 { return .timeout }
            tracked.insert(id)
            return .succ(())
        }
        assertEquals(pending, [2])
        assertEquals(attempted, [1, 2, 3])
        assertEquals(tracked, [1, 3])
    }

    func testNoSwapIsConcludedWhileAFingerprintIsPending() {
        XCTAssertTrue(canConcludeNativeTabSwap(incomplete: false, hasFingerprintPendingWindows: false))
        XCTAssertFalse(canConcludeNativeTabSwap(incomplete: false, hasFingerprintPendingWindows: true))
        XCTAssertFalse(canConcludeNativeTabSwap(incomplete: true, hasFingerprintPendingWindows: false))
    }

    /// Why the comparison must not move past such a refresh: the new tab is the window whose fingerprint timed out
    func testSwapIsStillSeenOnceTheNewTabIsTracked() {
        let beforeSwap: [UInt32: WindowLifeStatus] = [1: .alive]
        let newTabPending: [UInt32: WindowLifeStatus] = [1: .invisible] // tab 2 is not tracked yet
        let newTabTracked: [UInt32: WindowLifeStatus] = [1: .invisible, 2: .alive]
        XCTAssertNil(nativeTabRemapCandidate(previous: beforeSwap, current: newTabPending, isMouseButtonDown: false))

        // Moving the comparison to the refresh with the pending tab misses the swap
        XCTAssertNil(nativeTabRemapCandidate(previous: newTabPending, current: newTabTracked, isMouseButtonDown: false))
        // Holding it finds the swap
        let candidate = nativeTabRemapCandidate(previous: beforeSwap, current: newTabTracked, isMouseButtonDown: false)
        assertEquals(candidate?.background, 1)
        assertEquals(candidate?.frontmost, 2)
    }
}
