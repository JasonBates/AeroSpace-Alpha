@testable import AppBundle
import Testing

@MainActor
@Suite(.serializedGlobally)
struct TreeNodeTest {
    init() { setUpWorkspacesForTests() }

    @Test func testChildParentCyclicReferenceMemoryLeak() {
        let workspace = Workspace.get(byName: name) // Don't cache root node
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)

        #expect(window.parent != nil)
        workspace.rootTilingContainer.unbindFromParent()
        #expect(window.parent == nil)
    }

    @Test func testRebindPreservesBindingDataAndMostRecentChild() throws {
        let parent = Workspace.get(byName: name).rootTilingContainer
        let first = TestWindow.new(id: 1, parent: parent, adaptiveWeight: 3)
        let second = TestWindow.new(id: 2, parent: parent)
        let prior = try #require(first.bind(to: parent, adaptiveWeight: 1, index: INDEX_BIND_LAST))
        #expect(prior.parent === parent)
        #expect(prior.index == 0)
        #expect(prior.adaptiveWeight == 3)
        #expect(parent.children == [second, first])
        #expect(parent.mostRecentChild === first)
        #expect(first.unboundStacktrace == nil)
    }

    @Test func testDetachRetainsDiagnosticUntilNextBinding() throws {
        let parent = Workspace.get(byName: name).rootTilingContainer
        let window = TestWindow.new(id: 1, parent: parent)
        window.unbindFromParent()
        #expect(try #require(window.unboundStacktrace).isEmpty == false)
        window.bind(to: parent, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(window.unboundStacktrace == nil)
        window.bind(to: NilTreeNode.instance, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        #expect(window.parent == nil)
        #expect(try #require(window.unboundStacktrace).isEmpty == false)
    }

    @Test func testIsEffectivelyEmpty() {
        let workspace = Workspace.get(byName: name)

        #expect(workspace.isEffectivelyEmpty)
        weak let window: TestWindow? = .new(id: 1, parent: workspace.rootTilingContainer)
        #expect(window != nil)
        #expect(!workspace.isEffectivelyEmpty)
        window!.unbindFromParent()
        #expect(workspace.isEffectivelyEmpty)

        // Don't save to local variable
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        #expect(!workspace.isEffectivelyEmpty)
    }

    @Test func testToLiveFocus_skipsEmptyFloatingContainer() {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            assertTrue(TestWindow.new(id: 2, parent: $0).focusWindow())
        }
        let dialog = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        assertTrue(dialog.focusWindow())

        dialog.unbindFromParent()
        assertEquals(workspace.toLiveFocus().windowOrNil?.windowId, 2)
    }

    @Test func testToLiveFocus_skipsEmptyTilingContainer() {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        assertTrue(TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer).focusWindow())
        let tilingWindow = TestWindow.new(id: 3, parent: workspace.rootTilingContainer)
        assertTrue(tilingWindow.focusWindow())

        tilingWindow.unbindFromParent()
        assertEquals(workspace.toLiveFocus().windowOrNil?.windowId, 2)
    }

    @Test func testBindWeightAuto_skipsTombstones() {
        let root = Workspace.get(byName: name).rootTilingContainer
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 2)
        TestWindow.new(id: 2, parent: root, adaptiveWeight: 10).lifeStatus = .invisible
        TestWindow.new(id: 3, parent: root, adaptiveWeight: 4)
        TilingContainer.newVTiles(parent: root, adaptiveWeight: 20).lifeStatus = .deadOrInvisible

        let window = TestWindow.new(id: 4, parent: root, adaptiveWeight: WEIGHT_AUTO)
        assertEquals(window.getWeight(root.orientation), 3) // (2 + 4) / 2
    }

    @Test func testBindWeightAuto_onlyTombstoneSiblings() {
        let root = Workspace.get(byName: name).rootTilingContainer
        TestWindow.new(id: 1, parent: root, adaptiveWeight: 10).lifeStatus = .dead
        TestWindow.new(id: 2, parent: root, adaptiveWeight: 20).lifeStatus = .invisible

        let window = TestWindow.new(id: 3, parent: root, adaptiveWeight: WEIGHT_AUTO)
        assertEquals(window.getWeight(root.orientation), 15) // (10 + 20) / 2
    }

    @Test func testBindWeightAuto_noSiblings() {
        let root = Workspace.get(byName: name).rootTilingContainer

        let window = TestWindow.new(id: 1, parent: root, adaptiveWeight: WEIGHT_AUTO)
        assertEquals(window.getWeight(root.orientation), 1)
    }

    @Test func testRootAbsorptionPreservesOrderWeightsAndMru() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        let root = workspace.rootTilingContainer
        let child = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1)
        child.layout = .accordion
        let first = TestWindow.new(id: 1, parent: child, adaptiveWeight: 100)
        let second = TestWindow.new(id: 2, parent: child, adaptiveWeight: 200)
        let third = TestWindow.new(id: 3, parent: child, adaptiveWeight: 300)
        assertTrue(second.focusWindow())

        workspace.normalizeContainers()
        #expect(workspace.rootTilingContainer === root)
        #expect(!child.isBound)
        assertEquals(root.orientation, .v)
        assertEquals(root.layout, .accordion)
        assertEquals(root.children, [first, second, third])
        assertEquals(root.children.map { $0.getWeight(root.orientation) }, [100, 200, 300])
        #expect(root.mostRecentChild === second)
        assertEquals(Array(root._mruChildren), [second, third, first])
    }

    @Test func testNormalizeContainers_dontRemoveRoot() {
        let workspace = Workspace.get(byName: name)
        weak let root = workspace.rootTilingContainer
        func test() {
            #expect(root != nil)
            #expect(root!.isEffectivelyEmpty)
            workspace.normalizeContainers()
            #expect(root != nil)
        }
        test()

        config.enableNormalizationFlattenContainers = true
        test()
    }

    @Test func testNormalizeContainers_singleWindowChild() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 0, parent: $0)
            TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0)
            }
        }
        workspace.normalizeContainers()
        assertEquals(
            .h_tiles([.window(0), .window(1)]),
            workspace.rootTilingContainer.layoutDescription,
        )
    }

    @Test func testNormalizeContainers_rootSingleContainerChild() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.get(byName: name)
        var window3: TestWindow!
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0)
                TestWindow.new(id: 2, parent: $0)
            }
            window3 = TestWindow.new(id: 3, parent: $0)
        }
        window3.unbindFromParent()
        workspace.normalizeContainers()
        assertEquals(
            workspace.rootTilingContainer.layoutDescription,
            .v_tiles([.window(1), .window(2)]),
        )
    }

    @Test func testNormalizeContainers_removeEffectivelyEmpty() {
        let workspace = Workspace.get(byName: name)
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                _ = TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1)
            }
        }
        assertEquals(workspace.rootTilingContainer.children.count, 1)
        workspace.normalizeContainers()
        assertEquals(workspace.rootTilingContainer.children.count, 0)
    }

    @Test func testNormalizeContainers_flattenContainers() {
        let workspace = Workspace.get(byName: name) // Don't cache root node
        workspace.rootTilingContainer.apply {
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 1, parent: $0, adaptiveWeight: 1)
            }
        }
        workspace.normalizeContainers()
        #expect(workspace.rootTilingContainer.children.singleOrNil() is TilingContainer)

        config.enableNormalizationFlattenContainers = true
        workspace.normalizeContainers()
        #expect(workspace.rootTilingContainer.children.singleOrNil() is TestWindow)
    }

    @Test func testMostRecentWindowRecursive_skipsEmptyFloatingContainer() {
        let workspace = Workspace.get(byName: name)
        var window2: Window!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            window2 = TestWindow.new(id: 2, parent: $0)
            TestWindow.new(id: 3, parent: $0)
        }
        window2.markAsMostRecentChild()
        TestWindow.new(id: 4, parent: workspace.floatingWindowsContainer).unbindFromParent()

        assertEquals(workspace.mostRecentWindowRecursive, window2)
    }

    @Test func testMostRecentWindowRecursive_skipsEmptyRootTilingContainer() {
        let workspace = Workspace.get(byName: name)
        let floating = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer).unbindFromParent()

        assertEquals(workspace.mostRecentWindowRecursive, floating)
    }
}
