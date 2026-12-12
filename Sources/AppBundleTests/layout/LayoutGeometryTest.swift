@testable import AppBundle
import Common
import XCTest

final class LayoutGeometryTest: XCTestCase {
    private let bounds = Rect(topLeftX: -1200, topLeftY: 30, width: 1200, height: 900)

    func testFractionalTileBoundariesShareGapsWithoutRounding() {
        let region = LayoutRegion.workspace(bounds)
        let tiles = region.tiles(axis: .h, weights: [321.25, 425.5, 453.25], gap: 9, adaptive: false)
        XCTAssertEqual(tiles.map(\.physical.width), [316.75, 416.5, 448.75])
        XCTAssertEqual(tiles.map(\.virtual.width), [321.25, 425.5, 453.25])
        XCTAssertEqual(tiles[0].physical.minX, bounds.minX)
        XCTAssertEqual(tiles[2].physical.maxX, bounds.maxX)
        XCTAssertEqual(tiles[1].physical.minX - tiles[0].physical.maxX, 9)
        let rows = tiles[1].tiles(axis: .v, weights: [300, 599], gap: 3, adaptive: true)
        XCTAssertEqual(rows[1].physical.maxY, bounds.maxY - 1)
        XCTAssertEqual(rows[1].virtual.minY, 330)
        XCTAssertEqual(rows[1].physical.minY, 331.5)
        XCTAssertEqual(rows[1].physical.width, 416.5)
    }

    func testManyAdaptiveSplitsConserveSpaceWithoutAWindowServer() throws {
        let region = LayoutRegion.workspace(bounds)
        for count in 2 ... 12 {
            for width in stride(from: 120, through: 2100, by: 10) {
                let desired = (1 ... count).map { CGFloat($0 * 97) }
                let gap = CGFloat(7)
                let adjusted = adaptiveTileWeights(desired, dimension: CGFloat(width), gap: gap, sameChildrenResized: true)
                let weights = adaptiveRawAllocation(
                    desiredRawWidths: adjusted,
                    minimumPhysicalWidths: Array(repeating: 40, count: count),
                    gapInsets: desired.indices.map { tileInset(index: $0, count: count, gap: gap) },
                    total: CGFloat(width),
                )
                let tiles = region.tiles(axis: .h, weights: weights, gap: gap, adaptive: true)
                XCTAssertEqual(tiles.count, count)
                XCTAssertTrue(tiles.allSatisfy { $0.physical.width >= 1 })
                XCTAssertEqual(try XCTUnwrap(tiles.last).physical.maxX, bounds.minX + CGFloat(width), accuracy: 0.000_001)
            }
        }
    }

    func testAccordionKeepsVirtualTileRegardlessOfFocus() {
        let region = LayoutRegion.workspace(bounds)
        for i in 0 ..< 5 {
            let (left, right) = accordionPadding(index: i, count: 5, recent: 2, padding: 30)
            let child = region.accordion(axis: .h, leading: left, trailing: right)
            XCTAssertEqual(child.virtual, bounds)
            XCTAssertEqual(child.physical.minX - bounds.minX, [0, 0, 30, 60, 30][i])
            XCTAssertEqual(bounds.maxX - child.physical.maxX, [30, 60, 30, 0, 0][i])
        }
    }

    func testFocusAndFullscreenOverrideSavedOrTiledPositions() {
        let frame = Rect(topLeftX: -600, topLeftY: 80, width: 500, height: 400)
        let saved = SavedFloatingFrame(frame, in: bounds)
        XCTAssertEqual(TiledPlacement(tile: bounds, focus: frame, fullscreen: bounds), .focus(frame))
        XCTAssertEqual(TiledPlacement(tile: frame, focus: nil, fullscreen: bounds), .fullscreen(bounds))
        let focused = FloatingPlacement(observed: nil, bounds: bounds, otherDisplay: nil, focus: frame, fullscreen: bounds, visible: true, pending: saved)
        XCTAssertEqual(focused, .focus(frame))
        let fullscreen = FloatingPlacement(observed: nil, bounds: bounds, otherDisplay: nil, focus: nil, fullscreen: bounds, visible: true, pending: saved)
        XCTAssertEqual(fullscreen, .fullscreen(bounds))
        let hidden = FloatingPlacement(observed: nil, bounds: bounds, otherDisplay: nil, focus: nil, fullscreen: nil, visible: false, pending: saved)
        XCTAssertEqual(hidden, .unchanged)
        let reveal = FloatingPlacement(observed: nil, bounds: bounds, otherDisplay: nil, focus: nil, fullscreen: nil, visible: true, pending: saved)
        XCTAssertEqual(reveal, .restore(frame))
    }

    func testTranslatedPanelFitsDestinationAndKeepsItsSize() {
        let source = Rect(topLeftX: 0, topLeftY: 0, width: 2400, height: 1800)
        let panel = Rect(topLeftX: 1800, topLeftY: 100, width: 500, height: 400)
        let placement = FloatingPlacement(observed: panel, bounds: bounds, otherDisplay: source, focus: nil, fullscreen: nil, visible: true, pending: nil)
        XCTAssertEqual(placement, .move(Point(x: -500, y: 80)))
    }
}
