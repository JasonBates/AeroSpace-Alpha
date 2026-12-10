@testable import AppBundle
import Common
import XCTest

@MainActor
final class PersistedLayoutTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    @discardableResult
    private func window(_ id: UInt32, _ parent: NonLeafTreeNodeObject, weight: CGFloat = 1, app: TestApp = .shared) -> TestWindow {
        let window = TestWindow.new(id: OpaqueWindowId(UInt64(id)), parent: parent, adaptiveWeight: weight, app: app)
        window.nativeWindowIdForTest = id
        return window
    }

    /// What a restart does: every window is detected again and filed on one workspace
    private func scatter(_ windows: [TestWindow], onto workspace: Workspace) {
        for window in windows { window.bind(to: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
    }

    func testRestoresTreesFloatingWindowsAndWorkspaces() async throws {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let w1 = window(1, a.rootTilingContainer, weight: 3)
        let nested = TilingContainer(parent: a.rootTilingContainer, adaptiveWeight: 2, .v, .accordion, index: INDEX_BIND_LAST)
        let w2 = window(2, nested)
        let w3 = window(3, nested)
        let w4 = window(4, b.rootTilingContainer)
        let w5 = window(5, b.floatingWindowsContainer)
        let saved = capturePersistedLayout()

        let all = [w5, w3, w1, w4, w2]
        scatter(all, onto: Workspace.get(byName: "restart"))
        let restored = try await applyPersistedLayout(saved, to: all)

        assertEquals(restored.count, 5)
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .v_accordion([.window(2), .window(3)])]))
        assertEquals(w1.getWeight(.h), 3)
        assertEquals(a.rootTilingContainer.children[1].getWeight(.h), 2) // A new container: the saved one is gone
        assertEquals(b.rootTilingContainer.layoutDescription, .h_tiles([.window(4)]))
        assertEquals(b.floatingWindows.map(\.windowId), [w5.windowId])
        assertEquals(Workspace.get(byName: "restart").rootTilingContainer.allLeafWindowsRecursive.count, 0)
    }

    func testFocusedWindowKeepsFocusWhenItMovesBack() async throws {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let w1 = window(1, a.rootTilingContainer)
        let w2 = window(2, b.rootTilingContainer)
        let saved = capturePersistedLayout()

        let restart = Workspace.get(byName: "restart")
        scatter([w1, w2], onto: restart)
        assertTrue(w2.focusWindow()) // macOS reports it focused before the layout is applied
        try await applyPersistedLayout(saved, to: [w1, w2])

        assertTrue(globalFocus.windowOrNil === w2)
        assertEquals(globalFocus.workspace.name, "b")
    }

    func testClosedWindowsArePrunedAndNewWindowsStay() async throws {
        let a = Workspace.get(byName: "a")
        let w1 = window(1, a.rootTilingContainer)
        let nested = TilingContainer(parent: a.rootTilingContainer, adaptiveWeight: 1, .v, .tiles, index: INDEX_BIND_LAST)
        let closed = window(2, nested)
        let w3 = window(3, a.rootTilingContainer)
        let saved = capturePersistedLayout()

        closed.unbindFromParent()
        scatter([w3, w1], onto: a)
        let new = window(9, a.rootTilingContainer) // Opened while AeroSpace was not running
        let restored = try await applyPersistedLayout(saved, to: [w1, w3, new])

        assertEquals(restored.count, 2)
        // The container the closed window left empty is gone; the unknown window is tiled after the restored ones
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(3), .window(9)]))
    }

    func testWindowOfAnotherProcessIsNotRestored() async throws {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let before = window(1, a.rootTilingContainer, app: TestApp(pid: 100))
        let saved = capturePersistedLayout()
        before.unbindFromParent()

        // Same macOS window id, as after a new login, but the app was started again
        let after = TestWindow.new(id: 77, parent: b.rootTilingContainer, app: TestApp(pid: 200))
        after.nativeWindowIdForTest = 1
        let restored = try await applyPersistedLayout(saved, to: [after])

        assertEquals(restored.count, 0)
        assertEquals(b.rootTilingContainer.layoutDescription, .h_tiles([.window(77)]))
    }

    func testWindowOfHiddenAppKeepsWorkspaceAndStaysParked() async throws {
        let a = Workspace.get(byName: "a")
        let w1 = window(1, a.rootTilingContainer)
        let w2 = window(2, a.rootTilingContainer)
        let saved = capturePersistedLayout()

        // After the restart the app is hidden, and normalizeLayoutReason has parked its window already
        let restart = Workspace.get(byName: "restart")
        w1.bind(to: restart.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        w2.layoutReason = .macos(prevParentKind: .tilingContainer)
        w2.bind(to: restart.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
        try await applyPersistedLayout(saved, to: [w1, w2])

        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
        assertTrue(w2.parent === a.macOsNativeHiddenAppsWindowsContainer)
        assertEquals(w2.layoutReason, .macos(prevParentKind: .tilingContainer))
    }

    func testSavedLayoutSurvivesEncoding() throws {
        let a = Workspace.get(byName: "a")
        window(1, a.rootTilingContainer, weight: 2.5)
        window(2, a.floatingWindowsContainer)
        let saved = capturePersistedLayout()
        let decoded = try JSONDecoder().decode(PersistedLayout.self, from: JSONEncoder().encode(saved))
        assertEquals(decoded, saved)
        assertEquals(decoded.windowCount, 2)
    }

    func testSaveRestartLoadAndRestore() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aerospace-layout-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "layout.json")
        let a = Workspace.get(byName: "a")
        let w1 = window(1, a.rootTilingContainer)
        let w2 = window(2, a.rootTilingContainer)

        // Nothing is written until the startup restore has run: the first refresh after a restart sees the
        // scattered windows, and must not replace the saved layout with them
        savePersistedLayoutIfChanged(to: url)
        assertFalse(FileManager.default.fileExists(atPath: url.path))
        assertFalse(await restorePersistedLayoutAtStartup()) // Nothing to restore; saving starts
        savePersistedLayoutIfChanged(to: url)
        assertTrue(FileManager.default.fileExists(atPath: url.path))

        // Restart: a new process with no state, the same windows detected again on another workspace
        resetPersistedLayoutStateForTests()
        let restart = Workspace.get(byName: "restart")
        scatter([w2, w1], onto: restart)
        loadPersistedLayout(from: url)
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: w1)) // Skips on-window-detected
        assertTrue(w1.parent === restart.rootTilingContainer) // Not moved yet: the startup pass rebuilds the tree
        savePersistedLayoutIfChanged(to: url) // Still not armed
        let applied = try await applyPersistedLayout(
            JSONDecoder().decode(PersistedLayout.self, from: Data(contentsOf: url)), to: [w1, w2],
        )
        assertEquals(applied.count, 2)
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
    }

    func testUnreadableOrOlderFileIsIgnored() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "aerospace-layout-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = Workspace.get(byName: "a")
        let w1 = window(1, a.rootTilingContainer)

        try Data("not json".utf8).write(to: url)
        loadPersistedLayout(from: url)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: w1))

        var older = capturePersistedLayout()
        older.version = PersistedLayout.currentVersion - 1
        try JSONEncoder().encode(older).write(to: url)
        loadPersistedLayout(from: url)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: w1))
    }

    func testSavingManyChangesIsCheap() async {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aerospace-layout-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Workspace.get(byName: "a")
        let windows = (1 ... 40).map { window(UInt32($0), a.rootTilingContainer) }
        _ = await restorePersistedLayoutAtStartup()

        // A mouse resize changes a weight on every refresh, so every refresh writes
        let start = Date()
        for step in 1 ... 200 {
            windows[0].setWeight(.h, CGFloat(step))
            savePersistedLayoutIfChanged(to: dir.appending(path: "layout.json"))
        }
        // Measured at 0.55 ms a write in a debug build. The bound is loose: it catches a write that got slow
        assertTrue(start.distance(to: .now) < 2)
    }

    /// AX timeout series (upstream 2a0035f5): a window whose type read timed out during the startup refresh is
    /// registered by a later refresh, after the one-shot startup restore. It still goes back to its workspace
    func testWindowRegisteredAfterTheStartupRestoreStillGoesBack() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aerospace-layout-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "layout.json")
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let tiled = window(1, a.rootTilingContainer)
        let floating = window(2, b.floatingWindowsContainer)
        _ = await restorePersistedLayoutAtStartup()
        savePersistedLayoutIfChanged(to: url)

        // Restart. Both windows time out during the startup refresh, so the startup pass finds neither
        resetPersistedLayoutStateForTests()
        loadPersistedLayout(from: url)
        assertFalse(await restorePersistedLayoutAtStartup())

        // The retry registers them on the focused workspace, as new windows
        let focused = Workspace.get(byName: "focused")
        scatter([tiled, floating], onto: focused)
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: tiled)) // Skips on-window-detected
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: floating))
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
        assertEquals(b.floatingWindows.map(\.windowId), [floating.windowId])
        assertEquals(focused.rootTilingContainer.allLeafWindowsRecursive.count, 0)
    }

    func testLateWindowGoesBackToItsWorkspaceOnce() async throws {
        let a = Workspace.get(byName: "a")
        let late = window(1, a.floatingWindowsContainer)
        let saved = capturePersistedLayout()
        resetPersistedLayoutStateForTests(pending: saved)

        let focused = Workspace.get(byName: "focused")
        late.bind(to: focused.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: late))
        assertTrue(late.parent === a.floatingWindowsContainer)

        // Placed once: from now on it is an ordinary window
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: late))
        let other = window(2, focused.rootTilingContainer)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: other))
    }
}
