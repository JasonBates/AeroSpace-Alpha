import Common
import Foundation

/// Use the same monitor snapshot for hidden windows and their occlusion covers.
/// Visible workspaces must finish layout before any inactive window is parked.
struct WorkspaceParking {
    struct Destination {
        let corner: OptimalHideCorner
        let monitor: MonitorInfo

        var cover: HideCornerCoverSpot {
            HideCornerCoverSpot(monitorTopLeft: monitor.rect.topLeftCorner, corner: corner)
        }
    }

    private var destinations: [Point: Destination] = [:]

    init(monitors: [MonitorInfo]) {
        for (monitor, spot) in zip(monitors, hideSpots(monitors.map(\.rect))) {
            destinations[monitor.rect.topLeftCorner] = Destination(corner: spot.corner, monitor: monitors[spot.monitorIndex])
        }
    }

    func destination(for monitor: MonitorInfo) -> Destination? {
        destinations[monitor.rect.topLeftCorner]
    }

    @MainActor static func reveal(_ workspace: Workspace) {
        for case let window as MacWindow in workspace.allInhabitedLeafWindowsRecursive {
            window.unhideFromCorner()
        }
    }

    @MainActor static func removeCovers() {
        HideCornerCovers.shared.hideAll()
    }

    @MainActor
    func hideInactiveWorkspaces() async throws {
        var covers: [HideCornerCoverSpot: Rect] = [:]
        for workspace in Workspace.all where !workspace.isVisible {
            guard let source = workspace.nodeMonitorInfo else { continue }
            let spot = destination(for: source)
            let windows = workspace.allInhabitedLeafWindowsRecursive
            for case let window as MacWindow in windows {
                // A previous hide may have suspended across a display or workspace change.
                guard !workspace.isVisible, workspace.nodeMonitorInfo != nil, window.nodeWorkspace === workspace else { continue }
                try await window.hideInCorner(spot?.corner ?? .bottomRightCorner, on: spot?.monitor)
            }
            guard workspace.nodeMonitorInfo != nil, !workspace.isVisible,
                  config.hiddenWindowsOcclusionCover, !windows.isEmpty else { continue }
            let cover = spot ?? Destination(corner: .bottomRightCorner, monitor: source)
            covers[cover.cover] = hideCornerCoverRect(visibleRect: cover.monitor.visibleRect, corner: cover.corner)
        }
        HideCornerCovers.shared.sync(covers)
    }
}
