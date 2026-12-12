@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct SummonWorkspaceCommandTest {
    init() { setUpWorkspacesForTests() }

    @Test func testParse() {
        assertEquals(parseCommand("summon-workspace").errorOrNil, "ERROR: Argument '<workspace>' is mandatory")
        testParseSingleCommandSucc("summon-workspace foo", SummonWorkspaceCmdArgs(rawArgs: []).with(\.target, .initialized(.parse("foo").getOrDie())))
    }

    @Test func testParseDoubleDash() {
        testParseSingleCommandSucc(
            "summon-workspace -- foo",
            SummonWorkspaceCmdArgs(rawArgs: []).with(\.target, .initialized(.parse("foo").getOrDie())),
        )
        testParseSingleCommandSucc(
            "summon-workspace --fail-if-noop -- foo",
            SummonWorkspaceCmdArgs(rawArgs: []).with(\.target, .initialized(.parse("foo").getOrDie())).with(\.failIfNoop, true),
        )
        assertEquals(parseCommand("summon-workspace --").errorOrNil, "ERROR: Argument '<workspace>' is mandatory")
        assertEquals(parseCommand("summon-workspace -- --fail-if-noop").errorOrNil, "ERROR: Workspace names starting with dash are disallowed")
    }

    @Test func testParseWhenVisible() {
        for action in SummonWorkspaceCmdArgs.WhenVisible.allCases {
            testParseSingleCommandSucc(
                "summon-workspace --when-visible \(action.rawValue) --fail-if-noop -- media",
                SummonWorkspaceCmdArgs(rawArgs: [])
                    .with(\.target, .initialized(.parse("media").getOrDie()))
                    .with(\.whenVisible, action)
                    .with(\.failIfNoop, true),
            )
        }
        assertNotNil(parseCommand("summon-workspace --when-visible teleport media").errorOrNil)
        assertNotNil(parseCommand("summon-workspace --when-visible -- media").errorOrNil)
    }

    private func desks() -> (MonitorInfo, MonitorInfo, TestWindow, TestWindow) {
        let monitors = lifecycleMonitors(2)
        setMonitorInfosForTests(monitors)
        let work = Workspace.get(byName: "work")
        let media = Workspace.get(byName: "media")
        let editor = TestWindow.new(id: 1, parent: work.rootTilingContainer)
        let player = TestWindow.new(id: 2, parent: media.rootTilingContainer)
        assertTrue(monitors[0].setVisibleWorkspace(work))
        assertTrue(monitors[1].setVisibleWorkspace(media))
        assertTrue(editor.focusWindow())
        return (monitors[0], monitors[1], editor, player)
    }

    @Test func testExplicitMoveMatchesDefaultAndRestoresPreviousWorkspace() async {
        let (left, right, editor, player) = desks()
        let planning = Workspace.get(byName: "planning")
        let media = right.visibleWorkspace
        config.workspaceToMonitorForceAssignment = ["work": [.main]]
        for command in ["summon-workspace media", "summon-workspace --when-visible move media"] {
            assertTrue(right.setVisibleWorkspace(planning))
            assertTrue(right.setVisibleWorkspace(media))
            assertTrue(editor.focusWindow())
            let result = await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(result.exitCode.rawValue, 0)
            assertTrue(left.visibleWorkspace === media)
            assertTrue(right.visibleWorkspace === planning)
            assertTrue(globalFocus.windowOrNil === player)
        }
    }

    @Test func testFocusVisitsPinnedWorkspaceWithoutMovingEitherDesk() async {
        let (left, right, _, player) = desks()
        config.workspaceToMonitorForceAssignment = ["work": [.main], "media": [.secondary]]
        let result = await parseCommand("summon-workspace --when-visible focus media").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(left.visibleWorkspace.name, "work")
        assertEquals(right.visibleWorkspace.name, "media")
        assertTrue(globalFocus.windowOrNil === player)
    }

    @Test func testSwapAndReturnKeepsFocusOnOriginalDisplay() async {
        let (left, right, editor, player) = desks()
        for window in [player, editor] {
            let name = window.nodeWorkspace.orDie().name
            let displaced = left.visibleWorkspace
            let result = await parseCommand("summon-workspace --when-visible swap \(name)").cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(result.exitCode.rawValue, 0)
            assertTrue(left.visibleWorkspace === window.nodeWorkspace)
            assertTrue(right.visibleWorkspace === displaced)
            assertTrue(globalFocus.windowOrNil === window)
        }
    }

    @Test func testSwapRefusesEitherPinBeforeChangingFocusOrPlacement() async {
        let (left, right, editor, _) = desks()
        for name in ["work", "media"] {
            config.workspaceToMonitorForceAssignment = [name: [name == "work" ? .main : .secondary]]
            let result = await parseCommand("summon-workspace --when-visible swap media").cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(result.exitCode.rawValue, 2)
            assertTrue(result.stderr.joined().contains(name))
            assertEquals(left.visibleWorkspace.name, "work")
            assertEquals(right.visibleWorkspace.name, "media")
            assertTrue(globalFocus.windowOrNil === editor)
        }
    }

    @Test func testHiddenTargetAlwaysSummonsAndFocusedTargetHonoursFailIfNoop() async {
        let (left, right, editor, _) = desks()
        let hidden = Workspace.get(byName: "music")
        assertTrue(right.bindWorkspace(hidden))
        for action in ["focus", "swap", "move"] {
            let command = "summon-workspace --when-visible \(action)"
            let result = await parseCommand("\(command) music").cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(result.exitCode.rawValue, 0)
            assertTrue(left.visibleWorkspace === hidden)
            assertTrue(globalFocus.workspace === hidden)
            let noop = await parseCommand("\(command) --fail-if-noop music").cmdOrDie.run(.defaultEnv, .emptyStdin)
            assertEquals(noop.exitCode.rawValue, 2)
            assertEquals(right.visibleWorkspace.name, "media")
            assertTrue(editor.focusWindow())
        }
    }
}
