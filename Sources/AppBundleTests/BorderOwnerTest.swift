@testable import AppBundle
import AppKit
import XCTest

final class BorderOwnerTest: XCTestCase {
    @MainActor
    func testDetachedPanelIsReplacedOnceEvenIfRedrawSchedulesAnotherCheck() async {
        let check = BorderPanelCheck(delay: .zero)
        var replacements = 0
        await check.schedule(isOnScreen: { false }, recover: {
            replacements += 1
            check.schedule(isOnScreen: { false }, recover: { XCTFail("Recursive repair") })
        }).value
        XCTAssertEqual(replacements, 1)
    }

    @MainActor
    func testBurstChecksAgainIfPanelLosesItsSpaceAfterFirstShow() async {
        let check = BorderPanelCheck(delay: .zero)
        var reads = 0
        var replacements = 0
        let first = check.schedule(isOnScreen: {
            reads += 1
            return reads == 1
        }, recover: { replacements += 1 })
        for _ in 0 ..< 60 {
            check.schedule(isOnScreen: { XCTFail("Duplicate check"); return false }, recover: { XCTFail() })
        }
        await first.value
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(replacements, 1)
    }

    @MainActor
    func testHidingCancelsStaleRepairAndVisibleReplacementIsLeftAlone() async {
        let check = BorderPanelCheck(delay: .zero)
        let old = check.schedule(isOnScreen: { false }, recover: { XCTFail("Revived a hidden border") })
        check.cancel()
        var reads = 0
        let current = check.schedule(isOnScreen: {
            reads += 1
            return true
        }, recover: { XCTFail("Replaced a visible border") })
        await old.value
        await current.value
        XCTAssertEqual(reads, 1)
    }

    func testClosedWindowCannotLeaveABorderFromItsCachedBounds() {
        let owner = WindowServerWindow(id: 812, pid: 91)
        var row: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: 812),
            kCGWindowOwnerPID as String: NSNumber(value: 91),
            kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: ["X": -120, "Y": 20, "Width": 80, "Height": 60] as [String: CGFloat],
        ]
        XCTAssertEqual(owner.frame(from: row), Rect(topLeftX: -120, topLeftY: 20, width: 80, height: 60))
        XCTAssertNil(WindowServerWindow(id: 812, pid: 92).frame(from: row))
        XCTAssertNil(WindowServerWindow(id: 811, pid: 91).frame(from: row))
        row[kCGWindowIsOnscreen as String] = false
        XCTAssertNil(owner.frame(from: row))
        row[kCGWindowIsOnscreen as String] = nil
        XCTAssertNil(owner.frame(from: row))
        XCTAssertNil(owner.frame(from: nil))
    }

    @MainActor
    func testClosingAnotherWindowChecksTheOwnerWithoutResettingFocusOrDimming() {
        var updates: [FocusOverlays.Update] = []
        let overlays = FocusOverlays { updates.append($0) }
        overlays.windowMayHaveClosed()
        XCTAssertEqual(updates, [.validateOwner])
    }
}
