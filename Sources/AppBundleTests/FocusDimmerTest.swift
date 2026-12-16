@testable import AppBundle
import Foundation
import XCTest

final class FocusDimmerTest: XCTestCase {
    private let hole = CGRect(x: 50, y: 40, width: 200, height: 100)

    func testRepeatedLayoutLeavesBothDimmedAndCutoutScreensClean() {
        for cutout in [CGRect.null, hole] {
            XCTAssertFalse(needsDimmerRedraw(from: cutout, to: cutout, panelFrameChanged: false, wasVisible: true))
        }
    }

    func testAddingMovingOrRemovingCutoutRedraws() {
        for next in [CGRect.null, hole.offsetBy(dx: 10, dy: 0)] {
            XCTAssertTrue(needsDimmerRedraw(from: hole, to: next, panelFrameChanged: false, wasVisible: true))
            XCTAssertTrue(needsDimmerRedraw(from: next, to: hole, panelFrameChanged: false, wasVisible: true))
        }
    }

    func testUnchangedCutoutRedrawsWhenPanelMovesResizesOrReappears() {
        for cutout in [CGRect.null, hole] {
            XCTAssertTrue(needsDimmerRedraw(from: cutout, to: cutout, panelFrameChanged: true, wasVisible: true))
            XCTAssertTrue(needsDimmerRedraw(from: cutout, to: cutout, panelFrameChanged: false, wasVisible: false))
        }
    }
}
