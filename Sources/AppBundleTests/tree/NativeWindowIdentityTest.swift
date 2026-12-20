@testable import AppBundle
import Common
import XCTest

@MainActor
final class NativeWindowIdentityTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    private let identity = NativeWindowIdentity()
    private var cancelled: [OpaqueWindowId] = []

    @discardableResult
    private func read(
        _ statuses: [UInt32: WindowLifeStatus], after prior: NativeWindowIdentity.BeforeRead? = nil,
        read: WindowListRead = .complete, pending: Set<UInt32> = [], writes: [OpaqueWindowId] = [], locked: Bool = false,
        mouseDownDuringRead: Bool = false, nativeTabs: Bool = true, recentClick: Bool = false,
    ) -> MacAppRefreshResult {
        let fingerprint = AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: true)
        let snapshot = NativeWindowIdentity.Snapshot(
            statuses: statuses, read: read, fingerprints: statuses.mapValues { _ in fingerprint }, fingerprintPending: pending,
            mouseDownDuringRead: mouseDownDuringRead,
        )
        return identity.reconcile(
            snapshot, after: prior ?? identity.beforeRead, nativeTabs: nativeTabs, mouseDown: false,
            locked: locked, recentClick: recentClick, pendingWrites: writes, cancelFrameWrite: { cancelled.append($0) },
        )
    }

    func testTabClickReleasedBeforeReconciliationKeepsTheOriginalSlot() throws {
        read([100: .alive])
        let logical = try XCTUnwrap(identity.logicalId(of: 100))
        let workspace = Workspace.get(byName: "other")
        let window = TestWindow.new(id: logical, parent: workspace.rootTilingContainer)
        // The worker delayed registration of the new tab. The main actor sees the button up.
        let pressed = read([100: .invisible], writes: [logical], mouseDownDuringRead: true)
        XCTAssertEqual(pressed.windows, [logical: .alive])
        XCTAssertTrue(cancelled.isEmpty)
        let released = read([100: .invisible, 200: .alive], writes: [logical])
        XCTAssertEqual(released.windows, [logical: .alive])
        XCTAssertEqual(identity.nativeId(of: logical), 200)
        XCTAssertTrue(window.nodeWorkspace === workspace)
        XCTAssertEqual(cancelled, [logical])
    }

    func testTabPressHoldsBothVisibilitiesWithoutRevivingClosedWindows() throws {
        read([100: .alive, 200: .invisible, 300: .alive])
        let first = try XCTUnwrap(identity.logicalId(of: 100))
        let second = try XCTUnwrap(identity.logicalId(of: 200))
        let closed = try XCTUnwrap(identity.logicalId(of: 300))
        let pressed = read([100: .invisible, 200: .alive], writes: [closed], mouseDownDuringRead: true)
        XCTAssertEqual(pressed.windows, [first: .alive, second: .invisible])
        XCTAssertEqual(cancelled, [closed])
    }

    func testClickDoesNotHoldVisibilityWhileLockedOrWithTabMatchingOff() throws {
        read([100: .alive])
        let logical = try XCTUnwrap(identity.logicalId(of: 100))
        let locked = read([100: .invisible], locked: true, mouseDownDuringRead: true)
        XCTAssertEqual(locked.windows[logical], .invisible)
        let disabled = read([100: .alive], mouseDownDuringRead: true, nativeTabs: false)
        XCTAssertEqual(disabled.windows[logical], .alive)
    }

    func testTabSwapCancelsSourceWriteAndOnlyPrunesIfFocusDidNotReturn() throws {
        read([100: .alive])
        let logical = try XCTUnwrap(identity.logicalId(of: 100))
        let window = TestWindow.new(id: logical, parent: globalFocus.workspace.rootTilingContainer)
        identity.recordFocus(200)
        let delayed = read([100: .invisible, 200: .invisible], writes: [logical])
        XCTAssertEqual(delayed.deferredTabSource, 100)
        XCTAssertTrue(delayed.shouldRetry)
        XCTAssertTrue(cancelled.isEmpty)
        let swapped = read([100: .invisible, 200: .alive], writes: [logical])
        XCTAssertEqual(swapped.windows, [logical: .alive])
        XCTAssertEqual(cancelled, [logical])
        XCTAssertEqual(window.nativeGeometryGeneration, 1)
        XCTAssertEqual(identity.nativeId(of: logical), 200)
        XCTAssertNil(identity.logicalId(of: 100))
        let tracked: [UInt32: Int] = [100: 1, 200: 2]
        XCTAssertEqual(identity.beforeRead.retainingWindows(tracked), [200: 2])
        identity.recordFocus(100)
        XCTAssertEqual(identity.beforeRead.retainingWindows(tracked), tracked)
    }

    func testKnownDestinationDoesNotStealAnotherWorkspaceOrCancelItsFrame() throws {
        read([100: .alive, 200: .invisible])
        let source = try XCTUnwrap(identity.logicalId(of: 100))
        let destination = try XCTUnwrap(identity.logicalId(of: 200))
        let sourceWindow = TestWindow.new(id: source, parent: globalFocus.workspace.rootTilingContainer)
        let destinationWindow = TestWindow.new(id: destination, parent: Workspace.get(byName: "other").floatingWindowsContainer)
        identity.recordFocus(200)
        XCTAssertNil(identity.beforeRead.pendingFocus)
        let result = read([100: .invisible, 200: .alive], writes: [source, destination])
        XCTAssertEqual(result.windows, [source: .invisible, destination: .alive])
        XCTAssertTrue(cancelled.isEmpty)
        // No click: an independent window, not a merged tab. Neither moves
        XCTAssertTrue(sourceWindow.parent === globalFocus.workspace.rootTilingContainer)
        XCTAssertTrue(destinationWindow.parent === Workspace.get(byName: "other").floatingWindowsContainer)
    }

    /// A tab merged in from a window on another workspace (Window > Merge All Windows) kept its logical window.
    /// Clicking it shows it in place of the hidden tab: it takes that tab's slot, so the group does not move
    func testClickedMergedTabTakesTheHiddenTabsSlotButKeepsItsIdentity() throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(Workspace.get(byName: "other")))
        read([100: .alive, 200: .invisible])
        let source = try XCTUnwrap(identity.logicalId(of: 100))
        let destination = try XCTUnwrap(identity.logicalId(of: 200))
        let root = globalFocus.workspace.rootTilingContainer
        let sourceWindow = TestWindow.new(id: source, parent: root)
        let destinationWindow = TestWindow.new(id: destination, parent: Workspace.get(byName: "other").rootTilingContainer)
        let result = read([100: .invisible, 200: .alive], writes: [source, destination], recentClick: true)
        XCTAssertEqual(result.windows, [source: .invisible, destination: .alive])
        XCTAssertTrue(cancelled.isEmpty)
        XCTAssertEqual(identity.nativeId(of: destination), 200)
        XCTAssertTrue(destinationWindow.parent === root)
        XCTAssertTrue(sourceWindow.parent === Workspace.get(byName: "other").rootTilingContainer)
    }

    func testStaleListCannotClearNewFocusAndIncompleteListCannotForgetMapping() throws {
        read([100: .alive])
        let logical = try XCTUnwrap(identity.logicalId(of: 100))
        let prior = identity.beforeRead
        identity.recordFocus(200)
        XCTAssertTrue(read([100: .alive], after: prior).shouldRetry)
        XCTAssertEqual(identity.beforeRead.pendingFocus, 200)
        identity.recordFocus(nil)
        read([:], read: .timedOut, writes: [logical])
        XCTAssertEqual(cancelled, [logical])
        XCTAssertEqual(identity.logicalId(of: 100), logical)
        read([:], pending: [100])
        XCTAssertEqual(identity.logicalId(of: 100), logical)
        read([:])
        XCTAssertNil(identity.logicalId(of: 100))
        XCTAssertNil(identity.nativeId(of: logical))
    }

    func testLockDoesNotMergeMatchingWindows() throws {
        read([100: .alive])
        let source = try XCTUnwrap(identity.logicalId(of: 100))
        let result = read([100: .invisible, 200: .alive], writes: [source], locked: true)
        XCTAssertEqual(result.windows.count, 2)
        XCTAssertEqual(identity.nativeId(of: source), 100)
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testActualClosureAfterClickCannotSwapKnownDestination() throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        read([100: .alive, 200: .invisible])
        let source = try XCTUnwrap(identity.logicalId(of: 100))
        let destination = try XCTUnwrap(identity.logicalId(of: 200))
        let root = globalFocus.workspace.rootTilingContainer
        let side = day.monitors[1].visibleWorkspace.rootTilingContainer
        let old = TestWindow.new(id: source, parent: root)
        let next = TestWindow.new(id: destination, parent: side)
        let result = read([200: .alive], writes: [source, destination], recentClick: true)
        XCTAssertEqual(result.windows, [destination: .alive])
        XCTAssertEqual(cancelled, [source])
        XCTAssertTrue(old.parent === root)
        XCTAssertTrue(next.parent === side)
    }
}
