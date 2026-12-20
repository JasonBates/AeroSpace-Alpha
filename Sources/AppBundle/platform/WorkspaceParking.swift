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

    // Upstream #2482. Only overlap reads across applications. A single app
    // has one AX worker, and re-parking on the right never waits for a read.
    @MainActor
    static func park(
        _ windows: [Window], in workspace: Workspace, corner: OptimalHideCorner,
        hide: @escaping @MainActor @Sendable (Window) async throws -> Void,
    ) async throws {
        @MainActor func hideIfCurrent(_ window: Window) async throws {
            try checkCancellation(.cancellable)
            guard !workspace.isVisible, workspace.nodeMonitorInfo != nil, window.nodeWorkspace === workspace else { return }
            try await hide(window)
        }
        var firstPid: Int32?
        for window in windows where corner == .bottomLeftCorner || !window.isHiddenInCorner {
            if let firstPid, firstPid != window.app.pid {
                // Preserve submission order for windows sharing an AX worker.
                let batches = windows.grouped(by: { $0.app.pid })
                _ = try await batches.values.mapConcurrentlyOnMain(.cancellable) { batch in
                    for item in batch { try await hideIfCurrent(item) }
                }
                return
            }
            firstPid = window.app.pid
        }
        for window in windows { try await hideIfCurrent(window) }
    }

    @MainActor
    func hideInactiveWorkspaces() async throws {
        var covers: [HideCornerCoverSpot: Rect] = [:]
        for workspace in Workspace.all where !workspace.isVisible {
            guard let source = workspace.nodeMonitorInfo else { continue }
            let spot = destination(for: source)
            let windows = workspace.allInhabitedLeafWindowsRecursive
            let corner = spot?.corner ?? .bottomRightCorner
            try await Self.park(windows, in: workspace, corner: corner) { window in
                try await (window as? MacWindow)?.hideInCorner(corner, on: spot?.monitor)
            }
            guard workspace.nodeMonitorInfo != nil, !workspace.isVisible,
                  config.hiddenWindowsOcclusionCover, !windows.isEmpty else { continue }
            let cover = spot ?? Destination(corner: .bottomRightCorner, monitor: source)
            covers[cover.cover] = hideCornerCoverRect(visibleRect: cover.monitor.visibleRect, corner: cover.corner)
        }
        HideCornerCovers.shared.sync(covers)
    }
}
