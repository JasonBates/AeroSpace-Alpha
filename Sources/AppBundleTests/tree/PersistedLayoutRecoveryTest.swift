@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class PersistedLayoutRecoveryTest: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appending(path: "layout-recovery-\(UUID().uuidString).json")

    override func setUp() async throws { setUpWorkspacesForTests() }

    override func tearDown() async throws {
        resetPersistedLayoutStateForTests()
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func tile(_ id: UInt32, on workspace: Workspace, app: TestApp = .shared) -> TestWindow {
        let window = TestWindow.new(id: OpaqueWindowId(UInt64(id)), parent: workspace.rootTilingContainer, app: app)
        window.nativeWindowIdForTest = id
        return window
    }

    func testManualResizeRecomputesCenteredFrameAcrossRepeatedDisplayChanges() async throws {
        // Run the resize command once. A narrow display clamps the frame without changing the stored delta.
        for (step, width) in [2540, 1500, 500, 2540].enumerated() {
            setUpWorkspacesForTests()
            let rect = Rect(topLeftX: 0, topLeftY: 0, width: CGFloat(width), height: 1000)
            setMonitorInfosForTests([LifecycleMonitor(monitorAppKitNsScreenScreensId: 1, name: "Main", rect: rect, isMain: true)])
            config.adaptiveLayout.enabled = .constant(false)
            config.singleWindowWidthRules = [SingleWindowWidthRule(minMonitorWidth: 0, widthPercent: 50)]
            let workspace = globalFocus.workspace
            let window = tile(1, on: workspace)
            XCTAssertTrue(window.focusWindow())
            if step == 0 {
                let result = await parseCommand("resize width +300").cmdOrDie.run(.defaultEnv, .emptyStdin)
                XCTAssertEqual(result.exitCode.rawValue, 0)
            } else {
                let saved = try JSONDecoder().decode(PersistedLayout.self, from: Data(contentsOf: url))
                let placed = try await applyPersistedLayout(saved, to: [window])
                XCTAssertEqual(placed.count, 1)
            }
            try await workspace.layoutWorkspace()
            let frame = try await window.getAxRect(.nonCancellable)
            XCTAssertEqual(try XCTUnwrap(frame).width, min(rect.width, rect.width / 2 + 300), accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(frame).center.x, rect.center.x, accuracy: 0.01)
            XCTAssertEqual(window.singleWindowWidthAdjustment, 300)
            _ = await restorePersistedLayoutAtStartup()
            savePersistedLayoutIfChanged(to: url)
        }
    }

    func testLateWindowOnlyClaimsTheMatchingProcessAndNativeWindowOnce() async throws {
        let app = TestApp(pid: 101, bundleId: "test.example")
        let original = tile(1, on: Workspace.get(byName: "home"), app: app)
        original.singleWindowWidthAdjustment = -100
        try JSONEncoder().encode(capturePersistedLayout()).write(to: url)
        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        let here = globalFocus.workspace
        let changedBundle = tile(10, on: here, app: TestApp(pid: 101, bundleId: "test.other"))
        changedBundle.nativeWindowIdForTest = 1
        let changedProcess = tile(11, on: here, app: TestApp(pid: 202, bundleId: "test.example"))
        changedProcess.nativeWindowIdForTest = 1
        let changedNativeId = tile(12, on: here, app: app)
        for unknown in [changedBundle, changedProcess, changedNativeId] {
            assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: unknown))
            XCTAssertEqual(unknown.singleWindowWidthAdjustment, 0)
            XCTAssertTrue(unknown.nodeWorkspace === here)
        }
        let matching = tile(13, on: here, app: app)
        matching.nativeWindowIdForTest = 1
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: matching))
        XCTAssertEqual(matching.nodeWorkspace?.name, "home")
        XCTAssertEqual(matching.singleWindowWidthAdjustment, -100)
        matching.singleWindowWidthAdjustment = 45
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: matching))
        XCTAssertEqual(matching.singleWindowWidthAdjustment, 45)
    }

    func testInvalidDataIsIgnoredUntilANewLayoutCanBeSaved() async throws {
        let original = tile(1, on: globalFocus.workspace)
        original.singleWindowWidthAdjustment = 120
        let saved = capturePersistedLayout()
        let data = try JSONEncoder().encode(saved)
        var future = saved
        future.version += 1
        let missingIdentity = Data(String(decoding: data, as: UTF8.self).replacing("nativeWindowId", with: "unknown").utf8)
        for invalid in [data.dropLast(), missingIdentity, try JSONEncoder().encode(future)] {
            resetPersistedLayoutStateForTests()
            try invalid.write(to: url)
            loadPersistedLayout(from: url)
            assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: original))
            savePersistedLayoutIfChanged(to: url)
            XCTAssertEqual(try Data(contentsOf: url), invalid)
            assertFalse(await restorePersistedLayoutAtStartup())
            savePersistedLayoutIfChanged(to: url)
            XCTAssertEqual(try JSONDecoder().decode(PersistedLayout.self, from: Data(contentsOf: url)), saved)
        }
    }

    func testRepeatedRestorePrunesMissingTilesWithoutDuplicatingNewWindows() async throws {
        let home = Workspace.get(byName: "home")
        let first = tile(1, on: home)
        let second = tile(2, on: home)
        let missing = tile(3, on: home)
        let nested = TilingContainer.newVTiles(parent: home.rootTilingContainer, adaptiveWeight: 2, index: INDEX_BIND_LAST)
        second.bind(to: nested, adaptiveWeight: 3, index: INDEX_BIND_LAST)
        missing.bind(to: nested, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        second.singleWindowWidthAdjustment = 110
        let saved = capturePersistedLayout()
        missing.unbindFromParent()
        let fresh = tile(4, on: home)
        fresh.singleWindowWidthAdjustment = -70
        let restart = globalFocus.workspace
        first.bind(to: restart.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        second.bind(to: restart.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        XCTAssertTrue(second.focusWindow())

        for _ in 0 ..< 3 {
            let restored = try await applyPersistedLayout(saved, to: [fresh, second, first])
            XCTAssertEqual(restored.count, 2)
            XCTAssertEqual(home.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1, 2, 4])
            XCTAssertEqual(capturePersistedLayout().windowCount, 3)
            XCTAssertTrue(globalFocus.windowOrNil === second)
            XCTAssertTrue(home.isVisible)
            XCTAssertEqual(second.singleWindowWidthAdjustment, 110)
            XCTAssertEqual(fresh.singleWindowWidthAdjustment, -70)
        }
    }

    func testLateLegacyWindowCanBeResizedAndSavedWithoutTrustingAChangedLaunchTime() async throws {
        // Each window has the same native ID and PID as its saved entry.
        // TestApp has no launch timestamp. A timestamp from an earlier process must never match.
        let json = """
            {"version":1,"monitors":[{"topLeftX":0,"topLeftY":0,"visibleWorkspace":"home","workspaces":[
                {"name":"home","parked":[],"root":{"layout":"tiles","orientation":"h","weight":1,"children":[]},
                 "floating":[{"id":{"nativeWindowId":1,"pid":101,"bundleId":"test.example","launchedAtMillis":42},"weight":1320},
                             {"id":{"nativeWindowId":2,"pid":101,"bundleId":"test.example"},"weight":1570}]}
            ]}]}
            """
        try Data(json.utf8).write(to: url)
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        let app = TestApp(pid: 101, bundleId: "test.example")
        let changed = tile(1, on: globalFocus.workspace, app: app)
        let late = tile(2, on: globalFocus.workspace, app: app)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: changed))
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: late))
        XCTAssertTrue(late.isFloating)
        XCTAssertEqual(late.nodeWorkspace?.name, "home")
        XCTAssertEqual(late.singleWindowWidthAdjustment, 0)
        late.singleWindowWidthAdjustment = 110
        savePersistedLayoutIfChanged(to: url)
        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        let again = tile(2, on: globalFocus.workspace, app: app)
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: again))
        XCTAssertEqual(again.singleWindowWidthAdjustment, 110)
        XCTAssertTrue(again.isFloating)
    }

    func testWindowAbsentThroughoutOneRestartStillRestoresAtTheNext() async throws {
        let app = TestApp(pid: 101, bundleId: "test.example")
        let original = tile(1, on: Workspace.get(byName: "remote"), app: app)
        original.singleWindowWidthAdjustment = 300
        _ = await restorePersistedLayoutAtStartup()
        savePersistedLayoutIfChanged(to: url)

        // AeroSpace restarts while the app keeps its first window on another macOS Space.
        // A newly opened window from that very same process is visible and triggers a save.
        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        let visible = tile(2, on: globalFocus.workspace, app: app)
        visible.singleWindowWidthAdjustment = -50
        XCTAssertTrue(app.windows.contains { $0 === original })
        XCTAssertEqual(app.windows.count, 2)
        savePersistedLayoutIfChanged(to: url)

        // Both windows now appear, under fresh logical IDs but with the original native identities.
        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        app.windows = []
        let newWindow = tile(22, on: globalFocus.workspace, app: app)
        newWindow.nativeWindowIdForTest = 2
        let returning = tile(11, on: globalFocus.workspace, app: app)
        returning.nativeWindowIdForTest = 1
        XCTAssertEqual(persistedIdentity(of: returning), persistedIdentity(of: original))
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: newWindow))
        XCTAssertEqual(newWindow.singleWindowWidthAdjustment, -50)
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: returning))
        XCTAssertEqual(returning.nodeWorkspace?.name, "remote")
        XCTAssertEqual(returning.singleWindowWidthAdjustment, 300)
    }

    private func saveWindowAndRestart() async {
        let original = tile(1, on: Workspace.get(byName: "remote"))
        original.singleWindowWidthAdjustment = 300
        _ = await restorePersistedLayoutAtStartup()
        savePersistedLayoutIfChanged(to: url)
        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
    }

    func testDeferredWindowInStartupEnumerationDoesNotRestoreOldDisplayOrTile() async throws {
        let displays = lifecycleMonitors(2)
        setMonitorInfosForTests(displays)
        let home = Workspace.get(byName: "remote")
        XCTAssertTrue(displays[1].setVisibleWorkspace(home))
        let original = tile(1, on: home)
        original.bindAsFloatingWindow(to: home)
        original.singleWindowWidthAdjustment = -130
        _ = await restorePersistedLayoutAtStartup()
        savePersistedLayoutIfChanged(to: url)

        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        _ = tile(2, on: globalFocus.workspace)
        savePersistedLayoutIfChanged(to: url)
        let saved = try JSONDecoder().decode(PersistedLayout.self, from: Data(contentsOf: url))
        XCTAssertEqual(saved.monitors.count, 1)
        XCTAssertEqual(saved.windowCount, 1)

        setUpWorkspacesForTests()
        let visible = tile(2, on: globalFocus.workspace)
        let restored = tile(1, on: globalFocus.workspace)
        XCTAssertTrue(restored.focusWindow())
        let placed = try await applyPersistedLayout(saved, to: [visible, restored])
        XCTAssertEqual(placed.count, 2)
        XCTAssertTrue(restored.isFloating)
        XCTAssertEqual(restored.nodeWorkspace?.name, "remote")
        XCTAssertEqual(restored.singleWindowWidthAdjustment, -130)
        XCTAssertTrue(globalFocus.windowOrNil === restored)
        XCTAssertTrue(globalFocus.workspace.isVisible)
        XCTAssertEqual(capturePersistedLayout().windowCount, 2)
    }

    func testMissingWindowExpiresAfterOneExtraRestartEvenWithMultipleSaves() async throws {
        await saveWindowAndRestart()
        for _ in 0 ..< 2 {
            let other = tile(2, on: globalFocus.workspace)
            for adjustment: CGFloat in [10, 20, 30] {
                other.singleWindowWidthAdjustment = adjustment
                savePersistedLayoutIfChanged(to: url)
            }
            setUpWorkspacesForTests()
            loadPersistedLayout(from: url)
            _ = await restorePersistedLayoutAtStartup()
        }
        let expired = tile(1, on: globalFocus.workspace)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: expired))
        XCTAssertEqual(expired.singleWindowWidthAdjustment, 0)
    }

    func testNormallyClosedWindowIsNotDeferred() async throws {
        await saveWindowAndRestart()
        let closed = tile(1, on: globalFocus.workspace)
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: closed))
        _ = tile(2, on: globalFocus.workspace)
        savePersistedLayoutIfChanged(to: url)
        closed.unbindFromParent()
        savePersistedLayoutIfChanged(to: url)

        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        let reused = tile(1, on: globalFocus.workspace)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: reused))
        XCTAssertEqual(reused.singleWindowWidthAdjustment, 0)
    }

    func testNativeIDReassignedToAnotherOwnerInvalidatesPendingPlacement() async throws {
        await saveWindowAndRestart()
        let replacement = tile(1, on: globalFocus.workspace, app: TestApp(pid: 42))
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: replacement))
        replacement.singleWindowWidthAdjustment = 75
        savePersistedLayoutIfChanged(to: url)

        setUpWorkspacesForTests()
        loadPersistedLayout(from: url)
        _ = await restorePersistedLayoutAtStartup()
        let obsolete = tile(1, on: globalFocus.workspace)
        assertFalse(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: obsolete))
        XCTAssertEqual(obsolete.singleWindowWidthAdjustment, 0)
        let current = tile(2, on: globalFocus.workspace, app: TestApp(pid: 42))
        current.nativeWindowIdForTest = 1
        assertTrue(try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: current))
        XCTAssertEqual(current.singleWindowWidthAdjustment, 75)
    }
}
