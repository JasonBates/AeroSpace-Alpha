@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class FocusPresentationTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testInvisibleBordersSkipWindowQueriesButDragsCanCrossOntoAnEnabledScreen() {
        var settings = Config()
        XCTAssertFalse(settings.canDrawFocusBorder)
        settings.focusedWindowBorder = true
        settings.focusedWindowBorderWidth = .constant(0)
        XCTAssertFalse(settings.canDrawFocusBorder)
        settings.focusedWindowBorderWidth = .perMonitor([PerMonitorValue(description: .main, value: 0)], default: 0)
        XCTAssertFalse(settings.canDrawFocusBorder)
        settings.focusedWindowBorderWidth = .perMonitor([PerMonitorValue(description: .main, value: 0)], default: 3)
        XCTAssertTrue(settings.canDrawFocusBorder)
        settings.focusedWindowBorderWidth = .perMonitor([PerMonitorValue(description: .secondary, value: 4)], default: 0)
        XCTAssertTrue(settings.canDrawFocusBorder)
        settings.focusedWindowBorderOpacity = 0
        XCTAssertFalse(settings.canDrawFocusBorder)
    }

    func testBorderClearsTheDimmerOnlyInFocusMode() {
        let active = FocusOverlays.borderLevel(inFocusMode: true)
        XCTAssertEqual(active.rawValue, FocusOverlays.backdropLevel.rawValue + 1)
        XCTAssertEqual(FocusOverlays.borderLevel(inFocusMode: false), .floating)
    }

    func testLayoutOrdersBackdropBeforeRaisedBorderAndDragOnlyRefreshesBorder() async throws {
        let workspace = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(tile.focusWindow())
        let mode = FocusMode.shared
        let started = await mode.start(window: tile, workspace: workspace)
        XCTAssertTrue(started)
        defer { mode.stop() }
        let frame = try XCTUnwrap(mode.activeFrame)
        let raised = FocusOverlays.borderLevel(inFocusMode: true)
        var updates: [FocusOverlays.Update] = []
        let overlays = FocusOverlays { updates.append($0) }
        overlays.refreshAfterLayout()
        overlays.refreshBorder()
        overlays.stopTracking()
        overlays.refreshAfterLayout()
        XCTAssertEqual(updates, [
            .showBackdrop(frame), .refreshBorder(raised),
            .refreshBorder(raised), .refreshBorder(raised),
            .showBackdrop(frame), .refreshBorder(raised),
        ])

        updates.removeAll()
        mode.stop()
        overlays.hideBackdrop()
        overlays.refreshAfterLayout()
        overlays.refreshAfterLayout()
        XCTAssertEqual(updates, [.hideBackdrop, .resetBorderLevel(.floating), .refreshBorder(.floating), .refreshBorder(.floating)])
    }

    func testStoppingBeforeFirstLayoutRestoresBorderLevelWithoutStartingAFade() async {
        let workspace = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(tile.focusWindow())
        let started = await FocusMode.shared.start(window: tile, workspace: workspace)
        XCTAssertTrue(started)
        var updates: [FocusOverlays.Update] = []
        let overlays = FocusOverlays { updates.append($0) }
        overlays.refreshBorder()
        FocusMode.shared.stop()
        overlays.hideBackdrop()
        overlays.hideBackdrop()
        XCTAssertEqual(updates, [.refreshBorder(FocusOverlays.borderLevel(inFocusMode: true)), .resetBorderLevel(.floating)])
    }

    func testNativeTabReplacementClearsTheStaleCutoutBeforeFocusResyncs() async {
        let workspace = globalFocus.workspace
        let frame = Rect(topLeftX: 70, topLeftY: 100, width: 520, height: 450)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        XCTAssertTrue(window.focusWindow())
        let mode = FocusMode.shared
        let started = await mode.start(window: window, workspace: workspace)
        XCTAssertTrue(started)
        defer { mode.stop() }
        var updates: [FocusOverlays.Update] = []
        let overlays = FocusOverlays { updates.append($0) }
        overlays.refreshAfterLayout()
        updates.removeAll()
        window.invalidateNativeWindowGeometry()
        XCTAssertNil(mode.activeFrame)
        overlays.refreshAfterLayout()
        XCTAssertEqual(updates, [.hideBackdrop, .refreshBorder(FocusOverlays.borderLevel(inFocusMode: true))])
        await mode.syncWithFocus()
        XCTAssertFalse(mode.isActive)
        overlays.refreshAfterLayout()
        XCTAssertEqual(updates.last, .refreshBorder(.floating))
    }

    func testDisablingDuringDragClearsBothLayersAndMouseUpCannotReshowBorder() async {
        let workspace = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(tile.focusWindow())
        let started = await FocusMode.shared.start(window: tile, workspace: workspace)
        XCTAssertTrue(started)
        defer {
            TrayMenuModel.shared.isEnabled = true
            FocusMode.shared.stop()
        }
        var updates: [FocusOverlays.Update] = []
        let overlays = FocusOverlays { updates.append($0) }
        overlays.refreshAfterLayout()
        updates.removeAll()
        TrayMenuModel.shared.isEnabled = false
        overlays.refreshAfterLayout()
        overlays.stopTracking()
        XCTAssertEqual(updates, [.hideBackdrop, .resetBorderLevel(.floating), .hideBorder, .hideBorder])
    }

    func testBorderFollowsFloatingWindowsAndDragsButWaitsForNewTiles() throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let current = Rect(topLeftX: 390, topLeftY: 110, width: 650, height: 480)
        XCTAssertNil(FocusBorderPlacement(window: window, draggedId: nil))
        window.isFullscreen = true
        XCTAssertTrue(try XCTUnwrap(FocusBorderPlacement(window: window, draggedId: nil)).accepts(current))
        window.isFullscreen = false
        window.lastAppliedLayoutPhysicalRect = Rect(topLeftX: 100, topLeftY: 50, width: 650, height: 480)
        XCTAssertFalse(try XCTUnwrap(FocusBorderPlacement(window: window, draggedId: 2)).accepts(current))
        XCTAssertTrue(try XCTUnwrap(FocusBorderPlacement(window: window, draggedId: 1)).accepts(current))
        window.bindAsFloatingWindow(to: workspace)
        XCTAssertTrue(try XCTUnwrap(FocusBorderPlacement(window: window, draggedId: nil)).accepts(current))
        window.isAwaitingOnWindowDetected = true
        XCTAssertNil(FocusBorderPlacement(window: window, draggedId: 1))
    }

    func testBorderToleranceAppliesToOriginOnlyAndInvalidFramesStayHidden() {
        let tile = FocusBorderPlacement.tile(Rect(topLeftX: -200, topLeftY: 80, width: 100, height: 100))
        XCTAssertTrue(tile.accepts(Rect(topLeftX: -208, topLeftY: 88, width: 700, height: 40)))
        XCTAssertFalse(tile.accepts(Rect(topLeftX: -209, topLeftY: 88, width: 700, height: 40)))
        XCTAssertFalse(tile.accepts(Rect(topLeftX: -200, topLeftY: 71, width: 700, height: 40)))
        XCTAssertFalse(FocusBorderPlacement.follow.accepts(Rect(topLeftX: 0, topLeftY: 0, width: 0, height: 40)))
        XCTAssertFalse(FocusBorderPlacement.follow.accepts(Rect(topLeftX: .infinity, topLeftY: 0, width: 40, height: 40)))
    }

    func testBorderStyleExpandsSymmetricallyWithoutMovingItsCentre() {
        let frame = Rect(topLeftX: -400, topLeftY: -90, width: 200, height: 80).overlayFrame(mainDisplayHeight: 1080)
        XCTAssertEqual(frame, CGRect(x: -400, y: 1090, width: 200, height: 80))
        let style = FocusedWindowBorderStyle(colorHex: "0xffabcdef", width: 5, opacityPercent: 45, cornerRadius: 12, inset: 2)
        XCTAssertEqual(style.panelFrame(around: frame), CGRect(x: -403, y: 1087, width: 206, height: 86))
        XCTAssertEqual(style.outerRadius, 15)
        XCTAssertEqual(style.opacityFactor, 0.45)
        let inset = FocusedWindowBorderStyle(colorHex: "0xffabcdef", width: 5, opacityPercent: 110, cornerRadius: 12, inset: 10)
        XCTAssertEqual(inset.panelFrame(around: frame), frame)
        XCTAssertEqual(inset.opacityFactor, 1)
    }

    func testBorderAlignsBothEdgesAtTheTargetScreenScale() {
        let style = FocusedWindowBorderStyle(colorHex: "0xffabcdef", width: 4, opacityPercent: 100, cornerRadius: 10, inset: 0)
        let frame = CGRect(x: -100.4, y: 50.3, width: 88.7, height: 20.3)
        XCTAssertEqual(style.panelFrame(around: frame, scale: 1), CGRect(x: -104, y: 46, width: 96, height: 29))
        XCTAssertEqual(style.panelFrame(around: frame, scale: 2), CGRect(x: -104.5, y: 46.5, width: 97, height: 28))
        XCTAssertEqual(style.panelFrame(around: frame, scale: 0), style.panelFrame(around: frame, scale: 1))
    }

    func testInsetBorderKeepsAtLeastOnePixelForTinyWindows() {
        let style = FocusedWindowBorderStyle(colorHex: "0xffabcdef", width: 6, opacityPercent: 100, cornerRadius: 10, inset: 6)
        let tiny = CGRect(x: 0, y: 0, width: 0.1, height: 0.1)
        XCTAssertEqual(style.panelFrame(around: tiny, scale: 2), CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
    }

    func testBackdropSplitsWindowAcrossOffsetDisplaysAndFullyDimsAnUnrelatedDisplay() {
        let frame = Rect(topLeftX: -200, topLeftY: 100, width: 600, height: 400)
        let backdrop = FocusBackdrop(windowRect: frame, mainDisplayHeight: 1080)
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let left = bounds.offsetBy(dx: -1920, dy: 100)
        XCTAssertEqual(backdrop.cutout(on: left, bounds: bounds), CGRect(x: 1720, y: 480, width: 200, height: 400))
        XCTAssertEqual(backdrop.cutout(on: bounds, bounds: bounds), CGRect(x: 0, y: 580, width: 400, height: 400))
        XCTAssertTrue(backdrop.cutout(on: bounds.offsetBy(dx: 1920, dy: 0), bounds: bounds).isNull)
    }

    func testHeightAdjustmentKeepsCentreAndCannotExceedAShortScreen() {
        let source = lifecycleMonitors(1)[0]
        let small = FocusModeBaseGeometry(
            monitor: source, available: Rect(topLeftX: 90, topLeftY: 30, width: 1000, height: 450),
            adaptiveLayout: nil, preferredWidth: 450,
        )
        XCTAssertEqual(small.clampedHeight(-5), 449)
        XCTAssertEqual(small.clampedHeight(5000), 449)
        XCTAssertEqual(small.adjustedFrame(width: 250, heightAdjustment: 30).center, small.frame.center)
        let empty = FocusModeBaseGeometry(
            monitor: source, available: Rect(topLeftX: 0, topLeftY: 0, width: 100, height: 0),
            adaptiveLayout: nil, preferredWidth: nil,
        )
        XCTAssertEqual(empty.clampedHeight(400), 0)
    }

    func testEnteringFullscreenInvalidatesPendingFloatingOverride() async {
        let workspace = globalFocus.workspace
        let frame = Rect(topLeftX: 70, topLeftY: 100, width: 520, height: 450)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        XCTAssertTrue(window.focusWindow())
        window.onGetAxRect = {
            FocusMode.shared.stopForFullscreen()
            window.isFullscreen = true
        }
        let started = await FocusMode.shared.start(window: window, workspace: workspace)
        XCTAssertFalse(started)
        XCTAssertFalse(FocusMode.shared.isActive)
        XCTAssertEqual(window.setAxFrameCallCountForTest, 0)
    }

    func testRepeatedFocusLayoutsWriteOnceAndRepairExternalMoves() async throws {
        for floating in [false, true] {
            setUpWorkspacesForTests()
            let workspace = globalFocus.workspace
            let original = Rect(topLeftX: 70, topLeftY: 100, width: 520, height: 450)
            let parent: NonLeafTreeNodeObject = floating ? workspace.floatingWindowsContainer : workspace.rootTilingContainer
            let window = TestWindow.new(id: 1, parent: parent, rect: original)
            XCTAssertTrue(window.focusWindow())
            let mode = FocusMode.shared
            let started = await mode.start(window: window, workspace: workspace)
            XCTAssertTrue(started)
            defer { mode.stop() }
            let target = try XCTUnwrap(mode.frame(for: window, in: workspace))
            for _ in 0 ..< 10 { try await workspace.layoutWorkspace() }
            XCTAssertEqual(window.setAxFrameCallCountForTest, 1)
            window.setAxFrame(original.topLeftCorner, nil)
            for _ in 0 ..< 10 { try await workspace.layoutWorkspace() }
            let actual = try await window.getAxRect(.nonCancellable)
            XCTAssertEqual(actual, target)
            XCTAssertEqual(window.frameReasons, [.focusMode, .direct, .focusMode])
        }
    }

    func testFocusPreflightRequiresLiveMatchingBoundsAndAllowsSubpointRounding() {
        let target = Rect(topLeftX: 20.5, topLeftY: 50.2, width: 920.6, height: 740.1)
        func check(_ observed: Rect?) -> WindowOperationOutcome? {
            backgroundFramePreflight(reason: .focusMode, target: target.topLeftCorner, size: target.size, readOnly: false, observed: observed) {
                XCTFail("Focus Mode should not add an AX position read")
                return .timeout
            }
        }
        XCTAssertNil(check(nil))
        XCTAssertEqual(check(Rect(topLeftX: 21, topLeftY: 50, width: 921, height: 740)), .skipped)
        var resized = target
        resized.height -= 1
        XCTAssertNil(check(resized))
        var moved = target
        moved.topLeftY += 1
        XCTAssertNil(check(moved))
    }

    func testInsideClickKeepsFocusAndOutsideRestoresFloatingFrameExactlyOnce() async throws {
        let workspace = globalFocus.workspace
        let frame = Rect(topLeftX: 70, topLeftY: 100, width: 520, height: 450)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        XCTAssertTrue(window.focusWindow())
        let mode = FocusMode.shared
        let started = await mode.start(window: window, workspace: workspace)
        XCTAssertTrue(started)
        let override = try XCTUnwrap(mode.frame(for: window, in: workspace))
        try await workspace.layoutWorkspace()
        let focused = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(focused, override)
        XCTAssertFalse(mode.stopIfClickedOutside(at: override.center))
        XCTAssertTrue(mode.stopIfClickedOutside(at: override.bottomRightCorner))
        XCTAssertFalse(mode.stopIfClickedOutside(at: override.bottomRightCorner))
        XCTAssertEqual(window.frameReasons, [.focusMode, .focusMode])
        let restored = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, frame)
    }
}
