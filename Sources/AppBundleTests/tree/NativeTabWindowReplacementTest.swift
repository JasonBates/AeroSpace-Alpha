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

    /// Clicking a tab: the refresh enumerates while the button is down (the replacement 200 is not
    /// registered yet), and the button is released before that refresh reaches the main actor. That
    /// snapshot must not become the baseline, or the mouse-up refresh sees no transition, the old tab
    /// stays hidden and 200 is registered as a new window on the focused workspace.
    func testTabClickReleasedDuringEnumerationStillRemapsOnMouseUp() {
        var state = WindowEnumerationState()
        func record(_ observed: [UInt32: WindowLifeStatus], mouseDown: Bool) -> (background: UInt32, frontmost: UInt32)? {
            var statuses = observed
            return state.record(
                &statuses, pendingAtStart: nil, incomplete: false, fingerprintPending: [], nativeTabs: true, mouseDown: mouseDown,
            ) { _, _ in true }
        }
        XCTAssertNil(record([100: .alive], mouseDown: false))
        // Old tab is kept alive while the button is down, so focus and its tiling slot stay put
        let duringClick = WindowListRead.observe(
            tracked: [100] as [UInt32], enumerated: [], previous: [100: .alive], unresponsive: false, locked: false, isMouseButtonDown: true,
        )
        assertEquals(duringClick.statuses, [100: .alive])
        // Enumerated with the button down and reconciled after the release: it is still a button-down snapshot
        XCTAssertNil(record(duringClick.statuses, mouseDown: true))

        let candidate = record([100: .invisible, 200: .alive], mouseDown: false)
        assertEquals(candidate?.background, 100)
        assertEquals(candidate?.frontmost, 200)
    }

    /// Pressing the tab of a window merged in from another monitor must not show it there before the release
    func testHiddenTabPressedWithButtonDownStaysHiddenUntilRelease() {
        assertEquals(retainedWindowLifeStatus(previously: .invisible, isEnumerated: true, incomplete: true, isMouseButtonDown: true), .invisible)
        assertEquals(retainedWindowLifeStatus(previously: .alive, isEnumerated: true, incomplete: true, isMouseButtonDown: true), .alive)
        assertEquals(retainedWindowLifeStatus(previously: nil, isEnumerated: true, incomplete: true, isMouseButtonDown: true), .alive)
        assertEquals(retainedWindowLifeStatus(previously: .invisible, isEnumerated: true, incomplete: false), .alive)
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
}
