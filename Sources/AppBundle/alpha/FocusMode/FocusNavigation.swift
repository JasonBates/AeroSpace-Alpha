import Common

/// Decide once whether to take Focus Mode across a display boundary. The same decision
/// chooses the entry tile and allows the new workspace to keep the current mode.
@MainActor
struct FocusNavigation {
    private let crossing: (source: Workspace, entryEdge: CardinalDirection)?

    init(from source: Workspace, target: FocusCmdTarget) {
        let mode = FocusMode.shared
        if case .direction(let direction) = target, direction.orientation == .h,
           mode.canFollowAcrossMonitors, mode.workspaceName == source.name, source.isVisible
        {
            crossing = (source, direction.opposite)
        } else {
            crossing = nil
        }
    }

    func enter(_ destination: Workspace) -> Bool {
        if let crossing, let edge = destination.findInhabitedLeafWindowRecursive(snappedTo: crossing.entryEdge) {
            return edge.focusWindow()
        }
        return destination.focusWorkspace()
    }

    /// Run after any floating windows temporarily treated as tiles are back in their containers.
    func finish(_ result: BinaryExitCode) async -> BinaryExitCode {
        if result == .succ, let crossing, crossing.source !== globalFocus.workspace {
            await FocusMode.shared.syncWithFocus(allowMonitorCrossing: true)
        }
        return result
    }
}
