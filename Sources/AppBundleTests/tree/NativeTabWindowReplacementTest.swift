@testable import AppBundle
import AppKit
import Common
import Testing
import XCTest

@MainActor
final class NativeTabWindowReplacementTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testReplacementPreservesNestedTreeSlotAndWeight() {
        let root = Workspace.get(byName: name).rootTilingContainer
        let container = TilingContainer.newHTiles(parent: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 1, parent: container)
        let window = TestWindow.new(id: 2, parent: container, adaptiveWeight: 3)
        TestWindow.new(id: 3, parent: container)
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(window.windowId, 100)

        assertEquals(remapNativeTabWindow(background: 100, frontmost: 200, mapping: &mapping, window: window), 2)
        assertEquals(container.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
        assertEquals(window.getWeight(.h), 3)
        assertEquals(mapping.forward[2], 200)
        XCTAssertNil(mapping.backward[100])
        assertEquals(mapping.backward[200], 2)
    }

    func testNoReplacementWhenStaleWindowIsUnknown() {
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        XCTAssertNil(remapNativeTabWindow(background: 100, frontmost: 200, mapping: &mapping, window: nil))
        XCTAssertTrue(mapping.forward.isEmpty)
    }

    func testNoReplacementWhenStaleWindowIsAlreadyUnbound() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 100)
        window.unbindFromParent()
        XCTAssertNil(remapNativeTabWindow(background: 100, frontmost: 200, mapping: &mapping, window: window))
        assertEquals(mapping.forward[1], 100)
    }

    func testReplacementChangesExactlyTheGivenLogicalWindow() {
        let root = Workspace.get(byName: name).rootTilingContainer
        let untouched = TestWindow.new(id: 1, parent: root)
        let window = TestWindow.new(id: 2, parent: root)
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 100)
        mapping.put(2, 200)
        remapNativeTabWindow(background: 200, frontmost: 300, mapping: &mapping, window: window)
        XCTAssertTrue(untouched.isBound)
        XCTAssertTrue(window.isBound)
        assertEquals(mapping.forward[1], 100)
        assertEquals(mapping.forward[2], 300)
    }

    func testDetectsNativeTabReplacement() {
        let candidate = nativeTabRemapCandidate(previous: [100: .alive], current: [100: .invisible, 200: .alive], isMouseButtonDown: false)
        assertEquals(candidate?.background, 100)
        assertEquals(candidate?.frontmost, 200)
    }

    func testDoesNotReplaceLiveOrUntrackedPreviousWindow() {
        XCTAssertNil(nativeTabRemapCandidate(previous: [100: .alive], current: [100: .alive, 200: .alive], isMouseButtonDown: false))
        XCTAssertNil(nativeTabRemapCandidate(previous: [:], current: [200: .alive], isMouseButtonDown: false))
    }

    func testNativeTabReplacementNeedsMatchingFingerprints() {
        let regular = AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: true)
        // Firefox non-native fullscreen: AXUnknown subrole, no window buttons
        let overlay = AxNativeTabGroupFingerprint(axSubrole: "AXUnknown", hasCloseButton: false, hasFullscreenButton: false, hasMinimizeButton: false)
        XCTAssertTrue(nativeTabFingerprintsMatch(regular, regular))
        XCTAssertFalse(nativeTabFingerprintsMatch(regular, overlay))
        XCTAssertFalse(nativeTabFingerprintsMatch(nil, regular))
        XCTAssertFalse(nativeTabFingerprintsMatch(regular, nil))
    }

    func testDefersNativeTabReplacementWhileDragging() {
        XCTAssertNil(nativeTabRemapCandidate(previous: [100: .alive], current: [100: .invisible, 200: .alive], isMouseButtonDown: true))
    }

    /// Enumerations from a Finder trace: the selected tab 45 dragged out onto another monitor
    func testTabDraggedOutOfItsWindowIsPlacedWhereShown() {
        var tracker = WindowsChangedByPress()
        assertEquals(tracker.observe(enumerated: [45], isMouseButtonDown: false, hadRecentClick: false), [])
        // While dragged, Finder lists the window's next tab and the drag image instead
        assertEquals(tracker.observe(enumerated: [55670, 55710], isMouseButtonDown: true, hadRecentClick: true), [])
        // Released more than 2 seconds after the press: the drag itself proves the change came from the press
        assertEquals(tracker.observe(enumerated: [45, 55670], isMouseButtonDown: false, hadRecentClick: false), [45, 55670])
        assertEquals(tracker.observe(enumerated: [45, 55670], isMouseButtonDown: false, hadRecentClick: true), [])
    }

    /// Window > Merge All Windows: no enumeration with the button down, and the app merges after the release
    func testWindowsMergedRightAfterAClickArePlacedWhereShown() {
        var tracker = WindowsChangedByPress()
        assertEquals(tracker.observe(enumerated: [45, 40649], isMouseButtonDown: false, hadRecentClick: false), [])
        assertEquals(tracker.observe(enumerated: [45, 40649], isMouseButtonDown: false, hadRecentClick: true), [])
        assertEquals(tracker.observe(enumerated: [53052], isMouseButtonDown: false, hadRecentClick: true), [53052])
        // A change long after any click is not the click's doing
        assertEquals(tracker.observe(enumerated: [53052, 60000], isMouseButtonDown: false, hadRecentClick: false), [])
    }

    func testTabRemapNeedsNoCancellableRectFetch() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        window.onGetAxRect = { XCTFail("A logical remap must not fetch AX geometry or splice nodes") }
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 100)
        remapNativeTabWindow(background: 100, frontmost: 200, mapping: &mapping, window: window)
        XCTAssertNotNil(window.onGetAxRect)
    }

    func testEarlyFocusedTabWaitsForEnumerationAndCanRemapOnNextCycle() {
        XCTAssertFalse(shouldRegisterFocusedWindow(lifeStatus: .invisible, incomplete: false))
        XCTAssertFalse(shouldRegisterFocusedWindow(lifeStatus: .alive, incomplete: true))
        XCTAssertTrue(shouldRegisterFocusedWindow(lifeStatus: .alive, incomplete: false))
        let candidate = nativeTabRemapCandidate(previous: [100: .alive, 200: .invisible], current: [100: .invisible, 200: .alive], isMouseButtonDown: false)
        assertEquals(candidate?.background, 100)
        assertEquals(candidate?.frontmost, 200)
    }

    func testAppFocusingItsWindowOnAnotherWorkspaceMeansTheOldWindowClosed() {
        let source = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        let destination = TestWindow.new(id: 2, parent: Workspace.get(byName: "elsewhere").rootTilingContainer)
        XCTAssertFalse(canRemapNativeTabWindow(source: source, destination: destination))
        XCTAssertNil(nativeTabRemapCandidate(previous: [100: .alive], current: [200: .alive], isMouseButtonDown: false))
    }

    /// Three Finder windows merged into one: each tab kept its own tile. Showing another tab must not move the
    /// group to that tab's tile and reorder the other windows around it
    func testShownMergedTabTakesTheHiddenTabsSlot() {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(Workspace.get(byName: name)))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(Workspace.get(byName: "elsewhere")))
        let root = Workspace.get(byName: name).rootTilingContainer
        let hidden = TestWindow.new(id: 1, parent: root)
        let other = TestWindow.new(id: 2, parent: root)
        let shown = TestWindow.new(id: 3, parent: root)
        XCTAssertTrue(swapIntoShownTabSlot(shown: shown, hidden: hidden))
        XCTAssertTrue(root.children[0] === shown)
        XCTAssertTrue(root.children[1] === other)
        XCTAssertTrue(root.children[2] === hidden)

        // Merged in from a window on another monitor's workspace
        let elsewhere = TestWindow.new(id: 4, parent: Workspace.get(byName: "elsewhere").rootTilingContainer)
        XCTAssertTrue(swapIntoShownTabSlot(shown: elsewhere, hidden: shown))
        XCTAssertTrue(elsewhere.nodeWorkspace === Workspace.get(byName: name))
        XCTAssertTrue(shown.nodeWorkspace === Workspace.get(byName: "elsewhere"))
        XCTAssertFalse(swapIntoShownTabSlot(shown: elsewhere, hidden: elsewhere))
    }

    func testMergedTabTakesASlotInAContainerWaitingToBeFlattened() {
        for status in [TilingContainerLifeStatus.mustBeFlattened, .deadOrInvisible] {
            let root = Workspace.get(byName: "\(name)-\(status)").rootTilingContainer
            XCTAssertTrue(Workspace.get(byName: "\(name)-\(status)").focusWorkspace())
            let shown = TestWindow.new(id: status == .mustBeFlattened ? 11 : 21, parent: root, adaptiveWeight: 2)
            let nested = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
            let hidden = TestWindow.new(id: status == .mustBeFlattened ? 12 : 22, parent: nested, adaptiveWeight: 3)
            nested.lifeStatus = status
            XCTAssertTrue(swapIntoShownTabSlot(shown: shown, hidden: hidden))
            XCTAssertEqual(root.children, [hidden, nested])
            XCTAssertEqual(nested.children, [shown])
            XCTAssertTrue(shown.parent === nested)
            XCTAssertTrue(hidden.parent === root)
            XCTAssertEqual(shown.getWeight(.v), 3)
            XCTAssertEqual(hidden.getWeight(.h), 2)
            XCTAssertTrue(root.mostRecentWindowRecursive === shown)
        }
    }

    func testTileMovedByADropAnimationIsAppliedAgain() async throws {
        let workspace = Workspace.get(byName: name)
        let tile = Rect(topLeftX: 10, topLeftY: 40, width: 800, height: 600)
        let window = TestWindow.new(id: 31, parent: workspace.rootTilingContainer, rect: tile)
        window.lastAppliedLayoutPhysicalRect = tile
        let settled = try await window.forgetTileIfMovedAway()
        XCTAssertFalse(settled)
        XCTAssertEqual(window.lastAppliedLayoutPhysicalRect, tile)

        // The app refused the size but kept the position
        window.setAxFrame(tile.topLeftCorner, CGSize(width: 900, height: 600))
        let refusedSize = try await window.forgetTileIfMovedAway()
        XCTAssertFalse(refusedSize)

        window.setAxFrame(Point(x: 447, y: 51), nil)
        let moved = try await window.forgetTileIfMovedAway()
        XCTAssertTrue(moved)
        XCTAssertNil(window.lastAppliedLayoutPhysicalRect)
    }

    func testFloatingNativeTabPreservesItsParentAndFrame() {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        window.lastFloatingSize = CGSize(width: 700, height: 500)
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 100)
        XCTAssertTrue(canRemapNativeTabWindow(source: window, destination: nil))
        remapNativeTabWindow(background: 100, frontmost: 200, mapping: &mapping, window: window)
        XCTAssertTrue(window.parent === workspace.floatingWindowsContainer)
        assertEquals(window.lastFloatingSize, CGSize(width: 700, height: 500))
    }

    func testNativeFullscreenSpaceChangeIsNotTakenForTabSwap() {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: name).macOsNativeFullscreenWindowsContainer)
        XCTAssertFalse(canRemapNativeTabWindow(source: window, destination: nil))
    }

    func testBorderUsesNativeIdentityAndSkipsInvisibleWindows() {
        let window = TestWindow.new(id: OpaqueWindowId(4_294_967_301), parent: Workspace.get(byName: name).rootTilingContainer)
        XCTAssertNil(nativeWindowIdForBorder(window))
        window.nativeWindowIdForTest = 54321
        assertEquals(nativeWindowIdForBorder(window), 54321)
        window.lifeStatus = .invisible
        XCTAssertNil(nativeWindowIdForBorder(window))
    }

    func testRemapInvalidatesPhysicalGeometryAndMinimaButKeepsUserSizingAndFocus() {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let rect = Rect(topLeftX: 10, topLeftY: 20, width: 700, height: 500)
        window.lastAppliedLayoutVirtualRect = rect
        window.lastAppliedLayoutPhysicalRect = rect
        window.observedMinimumSize = ObservedMinimumSize(width: 650, height: 400)
        window.singleWindowWidthAdjustment = 50
        window.focusModeHeightAdjustment = 25
        window.isFullscreen = true
        XCTAssertTrue(window.focusWindow())
        workspaceFocusHold = nil
        rememberWindowWorkspace(window)
        var mapping = BiDictionary<OpaqueWindowId, UInt32>()
        mapping.put(1, 100)

        remapNativeTabWindow(background: 100, frontmost: 200, mapping: &mapping, window: window)
        XCTAssertNil(window.lastAppliedLayoutPhysicalRect)
        assertEquals(window.lastAppliedLayoutVirtualRect, rect)
        assertEquals(window.observedMinimumSize, ObservedMinimumSize())
        assertEquals(window.singleWindowWidthAdjustment, 50)
        assertEquals(window.focusModeHeightAdjustment, 25)
        XCTAssertTrue(window.isFullscreen)
        XCTAssertTrue(globalFocus.windowOrNil === window)
        XCTAssertNil(workspaceFocusHold)
        XCTAssertTrue(collectWindowMovedEvents().isEmpty)
        assertEquals(window.nativeGeometryGeneration, 1)
    }

    func testStandaloneOpenOrCloseAfterClickDoesNotMoveEveryWindowOfTheApp() {
        var tracker = WindowsChangedByPress()
        XCTAssertTrue(tracker.observe(enumerated: [1, 2], isMouseButtonDown: false, hadRecentClick: true).isEmpty)
        XCTAssertTrue(tracker.observe(enumerated: [1, 2, 3], isMouseButtonDown: false, hadRecentClick: true).isEmpty)
        XCTAssertTrue(tracker.observe(enumerated: [1, 2], isMouseButtonDown: false, hadRecentClick: true).isEmpty)
        XCTAssertEqual(tracker.observe(enumerated: [1, 4], isMouseButtonDown: false, hadRecentClick: true), [4])
    }

    func testDraggedTabChangesMonitorAndPreservesTheOtherTiles() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(3))
        let home = globalFocus.workspace
        let side = day.monitors[2].visibleWorkspace
        let other = day.open(in: side.rootTilingContainer)
        let tab = day.open(in: home.rootTilingContainer)
        XCTAssertTrue(tab.focusWindow())
        tab.setAxFrame(Point(x: 2100, y: 80), CGSize(width: 400, height: 300))
        try await tab.bindToMonitorWhereShown()
        XCTAssertTrue(tab.nodeWorkspace === side)
        XCTAssertTrue(globalFocus.windowOrNil === tab)
        XCTAssertEqual(side.rootTilingContainer.children, [other, tab])
    }

    func testDropIgnoresParkedAndSupersededFrames() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let home = globalFocus.workspace
        let tab = day.open(in: home.floatingWindowsContainer)
        let point = Point(x: 2100, y: 80)
        tab.setAxFrame(point, CGSize(width: 400, height: 300))
        tab.isHiddenInCornerForTest = true
        try await tab.bindToMonitorWhereShown()
        XCTAssertTrue(tab.nodeWorkspace === home)
        tab.isHiddenInCornerForTest = false
        tab.onGetAxRect = { tab.setAxFrame(.zero, nil) }
        try await tab.bindToMonitorWhereShown()
        XCTAssertTrue(tab.nodeWorkspace === home)
        tab.setAxFrame(point, nil)
        tab.onGetAxRect = { tab.invalidateNativeWindowGeometry() }
        try await tab.bindToMonitorWhereShown()
        XCTAssertTrue(tab.nodeWorkspace === home)
        try await tab.bindToMonitorWhereShown()
        XCTAssertTrue(tab.parent === day.monitors[1].visibleWorkspace.floatingWindowsContainer)
    }

    func testMixedFloatingAndTiledTabsDoNotSwapLayoutTypes() {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let tile = day.open(in: globalFocus.workspace.rootTilingContainer)
        let floating = day.open(in: day.monitors[1].visibleWorkspace.floatingWindowsContainer)
        XCTAssertFalse(swapIntoShownTabSlot(shown: tile, hidden: floating))
        XCTAssertTrue(floating.isFloating)
        XCTAssertFalse(tile.isFloating)
    }

    func testTornBackgroundTabRequiresSameAppDragAndMatchingDestination() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(3))
        let start = Point(x: 100, y: 100)
        let end = Point(x: 2100, y: 100)
        var tracker = WindowsChangedByPress()
        XCTAssertNil(tracker.possibleBackgroundDrop([45]))
        _ = tracker.observe(enumerated: [45], isMouseButtonDown: false, hadRecentClick: false)
        XCTAssertEqual(tracker.possibleBackgroundDrop([45, 52]), 52)
        XCTAssertNil(tracker.possibleBackgroundDrop([45, 52, 53]))
        let now = ContinuousClock.now
        var press = TabPress(pid: 101, start: start)
        press.release(pid: 102, at: end, now: now)
        XCTAssertNil(press.dropDisplay)
        press.release(pid: 101, at: start, now: now)
        XCTAssertNil(press.dropDisplay)
        press.release(pid: 101, at: Point(x: 130, y: 120), now: now)
        XCTAssertNil(press.dropDisplay) // A click whose pointer drifted
        press.release(pid: 101, at: Point(x: 500, y: 600), now: now)
        XCTAssertEqual(press.dropDisplay, day.monitors[1].rect) // Torn off without leaving the group's display
        press.release(pid: 101, at: end, now: now)
        XCTAssertTrue(press.isRecent(in: 101, now: now))
        XCTAssertFalse(press.isRecent(in: 102, now: now))
        XCTAssertFalse(press.isRecent(in: 101, now: now.advanced(by: .seconds(2))))
        // Pressed on an inactive app's window; that app is active by the time the button is released
        var inactive = TabPress(pid: 101, clicked: 102, start: start)
        inactive.release(pid: 102, at: start, now: now)
        XCTAssertTrue(inactive.isRecent(in: 102, now: now))
        XCTAssertFalse(inactive.isRecent(in: 103, now: now))
        let placement = TabPlacement.dropped(try XCTUnwrap(press.dropDisplay))
        XCTAssertNil(placement.target(at: start))
        XCTAssertNil(placement.target(at: Point(x: 9000, y: 400)))
        XCTAssertTrue(placement.target(at: end) === day.monitors[2].visibleWorkspace)
        let home = globalFocus.workspace
        let window = day.open(in: home.rootTilingContainer)
        window.setAxFrame(end, nil)
        let saved = tabPress
        defer { tabPress = saved }
        tabPress = press
        window.onGetAxRect = { tabPress = TabPress(pid: 101, start: start) }
        try await window.bindToMonitorWhereShown(placement)
        XCTAssertTrue(window.nodeWorkspace === home)
    }

    func testNeverSwapIntoAParkedHiddenOrNewlyRegisteredSlot() {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let tile = day.open(in: globalFocus.workspace.rootTilingContainer)
        let other = day.open(in: globalFocus.workspace.rootTilingContainer)
        let hidden = day.open(in: Workspace.get(byName: "hidden").rootTilingContainer)
        XCTAssertFalse(swapIntoShownTabSlot(shown: hidden, hidden: tile))
        tile.isHiddenInCornerForTest = true
        XCTAssertFalse(swapIntoShownTabSlot(shown: other, hidden: tile))
        tile.isHiddenInCornerForTest = false
        other.isAwaitingOnWindowDetected = true
        XCTAssertFalse(swapIntoShownTabSlot(shown: other, hidden: tile))
    }
}
