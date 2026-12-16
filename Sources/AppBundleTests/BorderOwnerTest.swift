@testable import AppBundle
import AppKit
import XCTest

final class BorderOwnerTest: XCTestCase {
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
