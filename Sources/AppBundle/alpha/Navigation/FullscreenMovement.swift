import Common

/// Only AeroSpace fullscreen is affected. A movement never requests a native macOS transition.
@MainActor
enum FullscreenMovement {
    /// macOS can accept a frame on a fullscreen display but put the window on an inactive Space.
    /// The fullscreen owner can belong to a different Alpha workspace, even a hidden one.
    static func isBlockedByNativeFullscreen(_ window: Window, destination: Workspace, focusFollowsWindow: Bool) -> Bool {
        guard destination.isVisible || focusFollowsWindow else { return false }
        let display = destination.workspaceMonitorInfo.rect
        guard window.nodeMonitorInfo?.rect != display else { return false }
        for workspace in Workspace.all {
            for case let container as MacosFullscreenWindowsContainer in workspace.children {
                for case let owner as Window in container.children where owner !== window {
                    if let frame = owner.onScreenFrame, display.contains(frame.center) { return true }
                }
            }
        }
        return false
    }

    /// Left/right expresses the intent to reveal the layout even if a boundary stops the window
    /// or wrapping leads back to the same display. A rejected command preserves fullscreen.
    static func finish(_ result: BinaryExitCode, moving window: Window, direction: CardinalDirection?) -> BinaryExitCode {
        if result == .succ && direction?.orientation == .h {
            window.isFullscreen = false
        }
        return result
    }

    /// Capture the covering tile before a bind changes the destination's most recent window.
    /// This also handles floating arrivals, which leave the tiling tree's focus unchanged.
    @discardableResult
    static func arrive(in destination: Workspace, _ move: () -> Bool) -> Bool {
        let coveringTile = destination.isVisible ? destination.rootTilingContainer.mostRecentNonEmptyWindowRecursive : nil
        guard move() else { return false }
        coveringTile?.isFullscreen = false
        return true
    }
}

extension Window {
    /// Explicit fullscreen takes precedence over Focus Mode, including a start awaiting a frame.
    @MainActor func setAeroSpaceFullscreen(_ enabled: Bool, noOuterGaps: Bool) {
        if enabled { FocusMode.shared.stopForFullscreen() }
        isFullscreen = enabled
        noOuterGapsInFullscreen = noOuterGaps
        markAsMostRecentChild()
    }
}
