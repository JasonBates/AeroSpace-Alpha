@testable import AppBundle
import Common
import XCTest

/// Replay the observations delivered by the AX worker. No NSRunningApplication or real AX windows.
@MainActor
final class WindowEnumerationOrderingTest: XCTestCase {
    private var state = WindowEnumerationState()
    private var mapping = BiDictionary<OpaqueWindowId, UInt32>()
    private let logical = OpaqueWindowId(101)
    private let independent = OpaqueWindowId(102)

    private func start() {
        state = WindowEnumerationState()
        mapping = BiDictionary()
        mapping.put(logical, 1)
        mapping.put(independent, 9)
        observe([1: .alive, 9: .alive])
    }

    @discardableResult
    private func observe(
        _ snapshot: [UInt32: WindowLifeStatus],
        incomplete: Bool = false,
        fingerprintPending: Set<UInt32> = [],
        mouseDown: Bool = false,
    ) -> [UInt32: WindowLifeStatus] {
        var statuses = snapshot
        let pending = state.pendingFocus
        let candidate = state.record(
            &statuses,
            pendingAtStart: pending,
            incomplete: incomplete,
            fingerprintPending: fingerprintPending,
            nativeTabs: true,
            mouseDown: mouseDown,
        ) { [mapping] _, destination in mapping.backward[destination] == nil }
        if let candidate {
            let remapped = remapNativeTabWindow(
                background: candidate.background,
                frontmost: candidate.frontmost,
                mapping: &mapping,
                window: nil,
            )
            XCTAssertEqual(remapped, logical)
        }
        XCTAssertEqual(mapping.forward[independent], 9)
        XCTAssertEqual(mapping.backward[9], independent)
        return statuses
    }

    func testReverseSwapWhenRefocusedTabStillTracked() {
        start()
        observe([1: .invisible, 2: .alive, 9: .alive])
        state.pendingFocus = 1
        observe([1: .invisible, 2: .invisible, 9: .alive])
        XCTAssertEqual(state.pendingFocus, 1)
        observe([2: .invisible, 1: .alive, 9: .alive])
        XCTAssertEqual(mapping.forward[logical], 1)
        XCTAssertNil(mapping.backward[2])
    }

    func testPartialReadsAtEveryStageOfASwap() {
        // Insert all combinations of four interruptions before, during and after a tab swap.
        for mask in 0 ..< 16 {
            start()
            if mask & 1 != 0 { observe([1: .alive, 9: .alive], incomplete: true) }
            state.pendingFocus = 2
            if mask & 2 != 0 { observe([1: .invisible, 2: .invisible, 9: .alive]) }
            let swapped: [UInt32: WindowLifeStatus] = [1: .invisible, 2: .alive, 9: .alive]
            if mask & 4 != 0 {
                let partial = observe(swapped, fingerprintPending: [3])
                XCTAssertNil(partial[2], "mask \(mask)")
                XCTAssertEqual(partial[9], .alive)
            }
            if mask & 8 != 0 {
                // An AX window ID times out after the new tab has been read.
                let decoded = decodeAxWindowList([2, 9]) { id in id == 9 ? .timeout : .succ(id) }
                XCTAssertNil(decoded.valueOrNilIfTimeout)
                let retained = state.lastStatuses.mapValues {
                    retainedWindowLifeStatus(previously: $0, isEnumerated: false, incomplete: true)
                }
                let partial = observe(retained, incomplete: true)
                XCTAssertFalse(shouldRegisterFocusedWindow(lifeStatus: partial[2], incomplete: true))
            }
            XCTAssertEqual(mapping.forward[logical], 1, "premature swap for mask \(mask)")
            observe(swapped)
            XCTAssertNil(state.pendingFocus)
            XCTAssertEqual(mapping.forward[logical], 2, "missed swap for mask \(mask)")
            XCTAssertNil(mapping.backward[1])
            observe([2: .alive, 9: .alive])
            XCTAssertEqual(mapping.backward[2], logical)
        }
    }

    func testStaleFocusIsSupersededDuringALostRead() {
        start()
        state.pendingFocus = 2
        observe([1: .invisible, 2: .invisible, 9: .alive])
        state.pendingFocus = 3
        observe([1: .invisible, 2: .alive, 9: .alive], incomplete: true)
        XCTAssertEqual(state.pendingFocus, 3)
        XCTAssertEqual(mapping.forward[logical], 1)
        observe([1: .invisible, 3: .alive, 9: .alive])
        XCTAssertNil(state.pendingFocus)
        XCTAssertEqual(mapping.forward[logical], 3)
        XCTAssertNil(mapping.backward[2])
    }

    func testTimingOutBeforeAClosedTabCannotReviveItAsAnIndependentWindow() {
        start()
        state.pendingFocus = 2
        observe([1: .invisible, 2: .invisible, 9: .alive])
        observe([9: .alive], incomplete: true)
        let current = observe([3: .alive, 9: .alive])
        XCTAssertNil(state.pendingFocus)
        XCTAssertNil(mapping.backward[3])
        XCTAssertTrue(shouldRegisterFocusedWindow(lifeStatus: current[3], incomplete: false))
    }

    func testKnownDestinationStaysIndependentAfterDeferredFingerprintAndRetry() {
        start()
        observe([1: .alive, 9: .invisible])
        let focusOtherWorkspace: [UInt32: WindowLifeStatus] = [1: .invisible, 9: .alive]
        let partial = observe(focusOtherWorkspace, fingerprintPending: [3])
        XCTAssertEqual(partial[9], .alive)
        observe(focusOtherWorkspace)
        XCTAssertEqual(mapping.forward[logical], 1)
    }

    func testSwitchingBackBeforeFingerprintRetryDoesNotRemap() {
        start()
        let pending = observe([1: .invisible, 2: .alive, 9: .alive], fingerprintPending: [3])
        XCTAssertNil(pending[2])
        observe([1: .alive, 2: .invisible, 9: .alive])
        XCTAssertEqual(mapping.forward[logical], 1)
        XCTAssertNil(mapping.backward[2])
    }

    func testRapidSwapsKeepOneLogicalIdAcrossTimeoutsAndPruning() {
        start()
        var current: UInt32 = 1
        for next: UInt32 in [2, 3, 2, 1, 3, 1, 2] {
            state.pendingFocus = next
            observe([current: .alive, 9: .alive], incomplete: true)
            observe([current: .invisible, next: .alive, 9: .alive])
            XCTAssertEqual(mapping.forward[logical], next)
            XCTAssertNil(mapping.backward[current])
            XCTAssertNil(state.pendingFocus)
            observe([next: .alive, 9: .alive])
            current = next
        }
    }
}
