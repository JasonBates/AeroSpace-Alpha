@testable import AppBundle
import Testing
import XCTest

@MainActor
final class MacosNativeFullscreenTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.automaticallyUnhideMacosHiddenApps = true
        for child in macosMinimizedWindowsContainer.children + macosPopupWindowsContainer.children {
            child.unbindFromParent()
        }
    }

    func testDetectedFullscreenRestoresAccordionOrder() async throws {
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        root.changeOrientation(.v)
        root.layout = .accordion
        TestWindow.new(id: 1, parent: root)
        let fullscreen = TestWindow.new(id: 2, parent: root)
        TestWindow.new(id: 3, parent: root)

        assertEquals(root.layoutDescription, .v_accordion([.window(1), .window(2), .window(3)]))

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()

        assertEquals(root.layoutDescription, .v_accordion([.window(1), .window(3)]))
        assertEquals(workspace.macOsNativeFullscreenWindowsContainer.children, [fullscreen])

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        assertEquals(root.layoutDescription, .v_accordion([.window(1), .window(2), .window(3)]))
    }

    /// AX timeout series: a timed out read is not "left fullscreen". The window stays parked with its restore point
    func testTimedOutReadDoesNotTakeAWindowOutOfFullscreen() async throws {
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 100)
        let fullscreen = TestWindow.new(id: 2, parent: root, adaptiveWeight: 200)
        TestWindow.new(id: 3, parent: root, adaptiveWeight: 300)
        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        assertTrue(fullscreen.parent === workspace.macOsNativeFullscreenWindowsContainer)

        fullscreen.macosStateReadTimesOutForTest = true // macOS still has it fullscreen; the app is slow to say so
        enumerationRetryRequestsForTests = []
        try await normalizeLayoutReason()
        assertEquals(enumerationRetryRequestsForTests, [.window(fullscreen.windowId)])
        assertTrue(fullscreen.parent === workspace.macOsNativeFullscreenWindowsContainer)
        assertEquals(fullscreen.layoutReason, .macos(prevParentKind: .tilingContainer))
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(3)]))

        // The next definite answers are handled as usual, and the restore point is still there
        fullscreen.macosStateReadTimesOutForTest = false
        try await normalizeLayoutReason()
        assertTrue(fullscreen.parent === workspace.macOsNativeFullscreenWindowsContainer)
        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
        assertEquals(fullscreen.getWeight(.h), 200)
        assertEquals(fullscreen.layoutReason, .standard)
    }

    /// AX timeout series: a timed out read is not "unminimized". The window keeps the workspace it was minimized from
    func testTimedOutReadDoesNotUnminimizeAWindow() async throws {
        let home = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: home.rootTilingContainer)
        let minimized = TestWindow.new(id: 2, parent: home.rootTilingContainer)
        minimized.isMacosMinimizedForTest = true
        try await normalizeLayoutReason()
        assertTrue(minimized.parent === macosMinimizedWindowsContainer)

        let elsewhere = Workspace.get(byName: "elsewhere")
        assertTrue(elsewhere.focusWorkspace()) // The home workspace is no longer shown
        minimized.macosStateReadTimesOutForTest = true
        enumerationRetryRequestsForTests = []
        try await normalizeLayoutReason()
        assertEquals(enumerationRetryRequestsForTests, [.window(minimized.windowId)])
        assertTrue(minimized.parent === macosMinimizedWindowsContainer)
        assertEquals(minimized.layoutReason, .macos(prevParentKind: .tilingContainer))

        // Restored from the Dock while its home workspace is hidden: it goes to the workspace on the same monitor
        minimized.macosStateReadTimesOutForTest = false
        minimized.isMacosMinimizedForTest = false
        try await normalizeLayoutReason()
        assertTrue(minimized.nodeWorkspace === elsewhere)
        assertEquals(minimized.layoutReason, .standard)
    }

    /// Nor does a timed out read put a window into fullscreen or the minimized container
    func testTimedOutReadDoesNotParkAWindow() async throws {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.isMacosFullscreenForTest = true
        window.macosStateReadTimesOutForTest = true
        try await normalizeLayoutReason()
        assertTrue(window.parent === workspace.rootTilingContainer)
        assertEquals(window.layoutReason, .standard)
    }

    func testDetectedFullscreenRestoresTilePositionAndWeights() async throws {
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        let left = TestWindow.new(id: 1, parent: root, adaptiveWeight: 100)
        let fullscreen = TestWindow.new(id: 2, parent: root, adaptiveWeight: 200)
        let right = TestWindow.new(id: 3, parent: root, adaptiveWeight: 300)

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        // Model automatic layout normalization, rather than an intentional resize.
        left.setLayoutWeight(.h, 250)
        right.setLayoutWeight(.h, 450)

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2), .window(3)]))
        assertEquals(left.getWeight(.h), 100)
        assertEquals(fullscreen.getWeight(.h), 200)
        assertEquals(right.getWeight(.h), 300)
    }

    func testDetectedFullscreenRestoresParentFlattenedByNormalization() async throws {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        root.changeOrientation(.v)
        root.layout = .accordion
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 100)
        let originalParent = TilingContainer(
            parent: root,
            adaptiveWeight: 300,
            .h,
            .accordion,
            index: INDEX_BIND_LAST,
        )
        let fullscreen = TestWindow.new(id: 2, parent: originalParent, adaptiveWeight: 200)
        let sibling = TestWindow.new(id: 3, parent: originalParent, adaptiveWeight: 400)

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        workspace.normalizeContainers()

        XCTAssertFalse(originalParent.isBound)
        assertEquals(root.layoutDescription, .v_accordion([.window(1), .window(3)]))

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        assertEquals(
            root.layoutDescription,
            .v_accordion([.window(1), .h_accordion([.window(2), .window(3)])]),
        )
        XCTAssertTrue(originalParent.isBound)
        guard originalParent.isBound else { return }
        assertEquals(originalParent.getWeight(.v), 300)
        assertEquals(fullscreen.getWeight(.h), 200)
        assertEquals(sibling.getWeight(.h), 400)
    }

    func testDetectedFullscreenRestoresChildAbsorbedIntoPreservedRoot() async throws {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        root.changeOrientation(.v)
        root.layout = .accordion
        let fullscreen = TestWindow.new(id: 1, parent: root, adaptiveWeight: 200)
        let right = TilingContainer(
            parent: root,
            adaptiveWeight: 400,
            .h,
            .accordion,
            index: INDEX_BIND_LAST,
        )
        let chrome = TestWindow.new(id: 2, parent: right, adaptiveWeight: 300)
        let slack = TestWindow.new(id: 3, parent: right, adaptiveWeight: 500)

        assertEquals(
            root.layoutDescription,
            .v_accordion([.window(1), .h_accordion([.window(2), .window(3)])]),
        )

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        workspace.normalizeContainers()

        XCTAssertTrue(root.isBound)
        XCTAssertTrue(workspace.rootTilingContainer === root)
        XCTAssertFalse(right.isBound)
        assertEquals(root.layoutDescription, .h_accordion([.window(2), .window(3)]))

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        assertEquals(
            workspace.rootTilingContainer.layoutDescription,
            .v_accordion([.window(1), .h_accordion([.window(2), .window(3)])]),
        )
        XCTAssertTrue(root.isBound)
        guard root.isBound else { return }
        XCTAssertTrue(workspace.rootTilingContainer === root)
        assertEquals(fullscreen.getWeight(.v), 200)
        assertEquals(right.getWeight(.v), 400)
        assertEquals(chrome.getWeight(.h), 300)
        assertEquals(slack.getWeight(.h), 500)
    }

    /// AX timeout series: the toggle doesn't guess. A fullscreen window whose read timed out isn't entered again
    func testCommandFailsInsteadOfGuessingWhenTheReadTimesOut() async throws {
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root)
        let fullscreen = TestWindow.new(id: 2, parent: root)
        assertTrue(fullscreen.focusWindow())
        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        assertTrue(fullscreen.parent === workspace.macOsNativeFullscreenWindowsContainer)

        fullscreen.macosStateReadTimesOutForTest = true
        let toggle = await parseCommand("macos-native-fullscreen").cmdOrDie.run(.defaultEnv.withWindowId(fullscreen.windowId), .emptyStdin)
        assertTrue(toggle.exitCode.rawValue != 0)
        assertTrue(toggle.stderr.joined().contains("didn't answer in time"))
        assertTrue(fullscreen.isMacosFullscreenForTest)
        assertTrue(fullscreen.parent === workspace.macOsNativeFullscreenWindowsContainer)

        // Once the app answers, leaving fullscreen puts the window back where it was
        fullscreen.macosStateReadTimesOutForTest = false
        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2)]))
    }

    func testMinimizeCommandFailsInsteadOfGuessingWhenTheReadTimesOut() async {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.macosStateReadTimesOutForTest = true
        let result = await parseCommand("macos-native-minimize").cmdOrDie.run(.defaultEnv.withWindowId(window.windowId), .emptyStdin)
        assertTrue(result.exitCode.rawValue != 0)
        assertTrue(result.stderr.joined().contains("didn't answer in time"))
        assertTrue(window.parent === workspace.rootTilingContainer)
    }

    func testCommandFullscreenRestoresOriginalPosition() async {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root)
        let originalParent = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
        let fullscreen = TestWindow.new(id: 2, parent: originalParent)
        TestWindow.new(id: 3, parent: originalParent)
        assertTrue(fullscreen.focusWindow())

        let enterResult = await parseCommand("macos-native-fullscreen on").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(enterResult.exitCode.rawValue, 0)
        workspace.normalizeContainers()
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(3)]))

        let exitResult = await parseCommand("macos-native-fullscreen off").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(exitResult.exitCode.rawValue, 0)
        assertEquals(
            root.layoutDescription,
            .h_tiles([.window(1), .v_tiles([.window(2), .window(3)])]),
        )
    }

    func testChangedOriginalParentFallsBack() async throws {
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root)
        let fullscreen = TestWindow.new(id: 2, parent: root)
        TestWindow.new(id: 3, parent: root)

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        TestWindow.new(id: 4, parent: root)

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(3), .window(4), .window(2)]))
    }

    func testMissingOriginalParentFallsBack() async throws {
        let workspace = Workspace.get(byName: name)
        let originalParent = TilingContainer.newVTiles(parent: workspace.rootTilingContainer, adaptiveWeight: 1)
        TestWindow.new(id: 1, parent: originalParent)
        let fullscreen = TestWindow.new(id: 2, parent: originalParent)

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        originalParent.unbindFromParent()

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        XCTAssertTrue(fullscreen.parent === workspace.rootTilingContainer)
        XCTAssertFalse(originalParent.isBound)
    }

    func testMovingAdjacentWindowFallsBackWithoutCrash() async throws {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        TestWindow.new(id: 1, parent: root)
        let originalParent = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
        let fullscreen = TestWindow.new(id: 2, parent: originalParent)
        let right = TestWindow.new(id: 3, parent: originalParent)

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        workspace.normalizeContainers()
        let movedTo = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
        right.bind(to: movedTo, adaptiveWeight: 1, index: INDEX_BIND_LAST)

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        XCTAssertTrue(fullscreen.parent === movedTo)
        XCTAssertTrue(right.parent === movedTo)
        XCTAssertFalse(originalParent.isBound)
    }

    func testClosingAdjacentWindowFallsBackWithoutCrash() async throws {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        let left = TestWindow.new(id: 1, parent: root)
        let originalParent = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
        let fullscreen = TestWindow.new(id: 2, parent: originalParent)
        let right = TestWindow.new(id: 3, parent: originalParent)

        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        workspace.normalizeContainers()
        right.closeAxWindow()

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()

        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2)]))
        XCTAssertTrue(left.parent === root)
        XCTAssertTrue(fullscreen.parent === root)
        XCTAssertFalse(originalParent.isBound)
        assertNil(right.parent)
    }
}
