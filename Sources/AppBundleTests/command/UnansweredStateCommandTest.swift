@testable import AppBundle
import ApplicationServices
import Common
import Testing
import XCTest

/// Commands that read a window's state once and act on it must not act on a guess when the app
/// doesn't answer in time
@MainActor
final class UnansweredStateCommandTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        for child in macosMinimizedWindowsContainer.children { child.unbindFromParent() }
    }

    func testFullscreenToggleChangesNothingWhenTheAppDoesNotAnswer() async {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        _ = window.focusWindow()
        // macOS has it fullscreen, AeroSpace hasn't noticed yet, and the app is too busy to say so
        window.isMacosFullscreenForTest = true
        window.macosStateReadTimesOutForTest = true

        let result = await parseCommand("macos-native-fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)

        assertTrue(result.exitCode.rawValue != 0)
        assertTrue(result.stderr.joined().contains("didn't answer in time"))
        assertTrue(window.isMacosFullscreenForTest) // Not toggled off on a guess
        assertTrue(window.parent === workspace.rootTilingContainer) // Not filed as fullscreen either
        assertEquals(window.layoutReason, .standard)
    }

    func testFullscreenToggleStillWorksWhenTheAppAnswers() async {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        _ = window.focusWindow()

        let result = await parseCommand("macos-native-fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)

        assertEquals(result.exitCode.rawValue, 0)
        assertTrue(window.isMacosFullscreenForTest)
        assertTrue(window.parent === workspace.macOsNativeFullscreenWindowsContainer)
    }

    func testMinimizeChangesNothingWhenTheAppDoesNotAnswer() async {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        _ = window.focusWindow()
        window.macosStateReadTimesOutForTest = true

        let result = await parseCommand("macos-native-minimize").cmdOrDie.run(.defaultEnv, .emptyStdin)

        assertTrue(result.exitCode.rawValue != 0)
        assertEquals(window.setNativeMinimizedCallCountForTest, 0)
        assertTrue(window.parent === workspace.rootTilingContainer)
    }

    func testMinimizeStillWorksWhenTheAppAnswers() async {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        _ = window.focusWindow()

        let result = await parseCommand("macos-native-minimize").cmdOrDie.run(.defaultEnv, .emptyStdin)

        assertEquals(result.exitCode.rawValue, 0)
        assertEquals(window.setNativeMinimizedCallCountForTest, 1)
        assertTrue(window.parent === macosMinimizedWindowsContainer)
    }

    func testWindowCountIsUnknownWhenAWindowDoesNotAnswer() {
        func count(_ ids: [AxResult<CGWindowID>]) -> Int? {
            axWindowsCount(.succ(decodeAxWindowList(ids, windowId: { $0 })))
        }
        // Two windows and Finder's desktop, which is in the list but is not a window
        assertEquals(count([.succ(1), .succ(2), .fail]), 2)
        assertEquals(count([.succ(1)]), 1)
        assertEquals(count([]), 0)
        // A partial answer must never look like the app's last window.
        assertNil(count([.succ(1), .timeout]))
        assertNil(axWindowsCount(AxResult<ResOrTimeout<[CGWindowID]>>.timeout))
        assertNil(axWindowsCount(AxResult<ResOrTimeout<[CGWindowID]>>.fail))
    }

    func testUnansweredStateIsUnknownAndAMissingAttributeIsOff() {
        assertEquals(AxResult.succ(true).asResOrTimeout.windowFlag, .succ(true))
        assertEquals(AxResult.succ(false).asResOrTimeout.windowFlag, .succ(false))
        assertEquals(AxResult<Bool>(.attributeUnsupported).asResOrTimeout.windowFlag, .succ(false))
        assertEquals(AxResult<Bool>(.noValue).asResOrTimeout.windowFlag, .succ(false))
        assertEquals(AxResult<Bool>(.cannotComplete).asResOrTimeout.windowFlag, .timeout)
    }
}
