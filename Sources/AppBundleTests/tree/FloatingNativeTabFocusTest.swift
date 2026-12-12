@testable import AppBundle
import Common
import XCTest

/// Replay AX window lists against the actual tab matcher, focus fallback and workspace layout.
@MainActor
final class FloatingNativeTabFocusTest: XCTestCase {
    private var state = WindowEnumerationState()
    private var mapping = BiDictionary<OpaqueWindowId, UInt32>()
    private let app = TestApp(pid: 401)
    private let other = TestApp(pid: 402)

    override func setUp() async throws {
        setUpWorkspacesForTests()
        workspaceFocusHold = nil
    }

    @discardableResult
    private func observe(
        _ panel: TestWindow,
        _ observed: [UInt32: WindowLifeStatus],
        pending: Set<UInt32> = [],
        read: WindowListRead = .complete,
        matching: Bool = true,
    ) -> MacAppRefreshResult {
        var statuses = observed
        let focus = state.pendingFocus
        let candidate = state.record(
            &statuses, pendingAtStart: focus, incomplete: read != .complete,
            fingerprintPending: pending, nativeTabs: true, mouseDown: false,
        ) { [mapping] source, destination in
            matching && mapping.backward[source] == panel.windowId &&
                canRemapNativeTabWindow(source: panel, destination: mapping.backward[destination].flatMap { Window.get(byId: $0) })
        }
        if let candidate {
            let changed = remapNativeTabWindow(
                background: candidate.background, frontmost: candidate.frontmost, mapping: &mapping, window: panel,
            )
            XCTAssertEqual(changed, panel.windowId)
            panel.nativeWindowIdForTest = candidate.frontmost
        }
        var known: [OpaqueWindowId: WindowLifeStatus] = [:]
        for (id, status) in statuses {
            guard let logical = mapping.backward[id], let window = Window.get(byId: logical) else { continue }
            window.lifeStatus = status
            known[logical] = status
        }
        let result = state.result(windows: known, read: read)
        result.reconcileFocus(for: app)
        return result
    }

    func testFloatingTabSwitchThroughPendingFocusAndTimeoutKeepsFocusAwayFromTiles() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let editor = day.open(in: workspace.rootTilingContainer, app: other)
        let notes = day.open(in: workspace.rootTilingContainer, app: other)
        let panel = day.open(in: workspace.floatingWindowsContainer, app: app)
        try await day.command("focus --window-id \(panel.windowId)")
        let original = try await day.frames([editor, notes, panel])
        var current = try XCTUnwrap(panel.nativeWindowId)
        mapping.put(panel.windowId, current)
        observe(panel, [current: .alive])
        for next: UInt32 in [27, current, 27, 28, 27] {
            state.pendingFocus = next
            let lagging: [UInt32: WindowLifeStatus] = [current: .invisible, next: .invisible]
            try await day.step("AXFocusedWindow arrives before AXWindows") {
                XCTAssertTrue(observe(panel, lagging).shouldRetry)
                XCTAssertEqual(panel.lifeStatus, .invisible)
                XCTAssertTrue(globalFocus.windowOrNil === panel, day.context)
            }
            try await day.step("a second app refreshes and the original app times out") {
                MacAppRefreshResult.empty.reconcileFocus(for: other)
                observe(panel, lagging, read: .timedOut)
                XCTAssertTrue(globalFocus.windowOrNil === panel, day.context)
            }
            try await day.step("AXWindows catches up") {
                observe(panel, [current: .invisible, next: .alive])
                XCTAssertEqual(mapping.forward[panel.windowId], next)
                XCTAssertTrue(globalFocus.windowOrNil === panel, day.context)
                XCTAssertTrue(panel.parent === workspace.floatingWindowsContainer)
            }
            try await day.assertFrames([editor, notes, panel], equalTo: original)
            current = next
        }
    }

    func testDeferredFingerprintDoesNotStealFocusFromALaterUserChoice() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let editor = day.open(in: workspace.rootTilingContainer, app: other)
        let panel = day.open(in: workspace.floatingWindowsContainer, app: app)
        try await day.command("focus --window-id \(panel.windowId)")
        let source = try XCTUnwrap(panel.nativeWindowId)
        mapping.put(panel.windowId, source)
        observe(panel, [source: .alive])
        let swap: [UInt32: WindowLifeStatus] = [source: .invisible, 41: .alive]
        observe(panel, swap, pending: [50])
        XCTAssertTrue(globalFocus.windowOrNil === panel)
        XCTAssertEqual(panel.lifeStatus, .invisible)
        XCTAssertEqual(mapping.forward[panel.windowId], source)
        try await day.command("focus --window-id \(editor.windowId)")
        observe(panel, swap)
        XCTAssertEqual(mapping.forward[panel.windowId], 41)
        XCTAssertTrue(globalFocus.windowOrNil === editor)
    }

    func testIndependentSpaceAndUnmatchedWindowStillFallBackToTile() throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let editor = day.open(in: workspace.rootTilingContainer, app: other)
        let panel = day.open(in: workspace.floatingWindowsContainer, app: app)
        let source = try XCTUnwrap(panel.nativeWindowId)
        mapping.put(panel.windowId, source)
        for pending: UInt32? in [nil, 55] {
            observe(panel, [source: .alive])
            XCTAssertTrue(panel.focusWindow())
            state.pendingFocus = pending
            observe(panel, [source: .invisible, 55: .invisible], matching: pending == nil)
            XCTAssertTrue(globalFocus.windowOrNil === editor)
            XCTAssertEqual(mapping.forward[panel.windowId], source)
            state.pendingFocus = nil
        }
    }

    func testNewFocusBeforeTimeoutDropsTheOldDeferral() throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let editor = day.open(in: workspace.rootTilingContainer, app: other)
        let panel = day.open(in: workspace.floatingWindowsContainer, app: app)
        let source = try XCTUnwrap(panel.nativeWindowId)
        mapping.put(panel.windowId, source)
        observe(panel, [source: .alive])
        XCTAssertTrue(panel.focusWindow())
        state.pendingFocus = 42
        let waiting: [UInt32: WindowLifeStatus] = [source: .invisible, 42: .invisible]
        observe(panel, waiting)
        XCTAssertTrue(globalFocus.windowOrNil === panel)
        state.pendingFocus = 43
        observe(panel, waiting, read: .timedOut)
        XCTAssertTrue(globalFocus.windowOrNil === editor)
    }

    func testClosedSourceCannotLeaveAnEarlierDeferralInPlace() throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let editor = day.open(in: workspace.rootTilingContainer, app: other)
        let panel = day.open(in: workspace.floatingWindowsContainer, app: app)
        let source = try XCTUnwrap(panel.nativeWindowId)
        mapping.put(panel.windowId, source)
        observe(panel, [source: .alive])
        XCTAssertTrue(panel.focusWindow())
        state.pendingFocus = 42
        observe(panel, [source: .invisible, 42: .invisible])
        XCTAssertTrue(globalFocus.windowOrNil === panel)
        // AX no longer tracks the original panel. The new native ID may be a different window.
        let closed = observe(panel, [42: .alive])
        XCTAssertNil(closed.deferredTabSource)
        XCTAssertTrue(globalFocus.windowOrNil === editor)
        XCTAssertNil(mapping.backward[42])
    }

    func testMergeKnownDocumentsSwitchAndDetachWithoutEmptyTiles() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let reference = day.open(in: root, app: other)
        let first = day.open(in: root, app: app)
        try await day.command("focus --window-id \(first.windowId)")
        let twoFrames = try await day.frames([reference, first])
        let documents = [first, day.open(in: root, app: app), day.open(in: root, app: app)]
        let ids = try documents.map { try XCTUnwrap($0.nativeWindowId) }
        for (window, id) in zip(documents, ids) { mapping.put(window.windowId, id) }
        let separate = Dictionary(uniqueKeysWithValues: ids.map { ($0, WindowLifeStatus.alive) })
        try await day.step("three documents before merging") {
            observe(first, separate)
        }
        let separateFrames = try await day.frames([reference] + documents)
        // macOS reports the other members of a merged group as invisible. These IDs already
        // have managed nodes, so unlike a fresh tab they must never overwrite one another.
        var previous = first
        for selected in [first, documents[2], documents[1], first] {
            try await day.step("merge or switch to another known document") {
                var merged = separate.mapValues { _ in WindowLifeStatus.invisible }
                merged[try XCTUnwrap(selected.nativeWindowId)] = .alive
                observe(previous, merged)
                updateFocusCache(selected)
            }
            XCTAssertTrue(globalFocus.windowOrNil === selected, day.context)
            XCTAssertEqual(root.inhabitedChildren.count, 2, day.context)
            try await day.assertFrames([reference, selected], equalTo: twoFrames)
            for (window, id) in zip(documents, ids) { XCTAssertEqual(mapping.backward[id], window.windowId) }
            previous = selected
        }
        try await day.step("move tabs to separate windows again") {
            observe(first, separate)
        }
        try await day.assertFrames([reference] + documents, equalTo: separateFrames)
    }
}
