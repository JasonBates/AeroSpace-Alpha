import AppKit
import Common

struct SummonWorkspaceCommand: Command {
    let args: SummonWorkspaceCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) -> BinaryExitCode {
        let workspace = Workspace.get(byName: args.target.val.raw)
        let monitor = globalFocus.workspace.workspaceMonitorInfo
        let current = monitor.visibleWorkspace
        if current == workspace {
            return switch args.failIfNoop {
                case true: .fail
                case false:
                    .succ(io.err("Workspace '\(workspace.name)' is already visible on the focused monitor. Tip: use --fail-if-noop to exit with non-zero code"))
            }
        }
        let prevMonitor = workspace.isVisible ? workspace.workspaceMonitorInfo : nil
        if let prevMonitor {
            switch args.whenVisible ?? .move {
                case .focus:
                    return .from(bool: workspace.focusWorkspace())
                case .swap:
                    // setVisibleWorkspace checks the incoming workspace before binding it. Check the
                    // other half first so a pinned workspace cannot leave us halfway through a swap.
                    guard isValidAssignment(workspace: current, point: prevMonitor.rect.topLeftCorner) else {
                        return assignmentError(current, prevMonitor, io)
                    }
                case .move: break
            }
        }
        guard monitor.setVisibleWorkspace(workspace) else {
            return assignmentError(workspace, monitor, io)
        }
        if let prevMonitor {
            let replacement = args.whenVisible == .swap ? current : getStubWorkspace(for: prevMonitor)
            check(
                prevMonitor.setVisibleWorkspace(replacement),
                "Incompatible replacement workspace (\(replacement)) for monitor (\(prevMonitor))",
            )
        }
        return .from(bool: workspace.focusWorkspace())
    }

    private func assignmentError(_ workspace: Workspace, _ monitor: MonitorInfo, _ io: CmdIo) -> BinaryExitCode {
        .fail(io.err("Can't move workspace '\(workspace.name)' to monitor '\(monitor.name)'. workspace-to-monitor-force-assignment doesn't allow it"))
    }
}
