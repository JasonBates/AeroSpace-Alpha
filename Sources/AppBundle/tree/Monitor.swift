import AppKit
import Common

@MainActor private var pointToMonitor: [Point: Monitor] = [:]

final class Monitor: TreeNode, NonLeafTreeNodeObject {
    // Capture while the display is still connected. Its ID may stop resolving on disconnect.
    private(set) var displayUUID: String?
    fileprivate var _info: MonitorInfo {
        didSet { displayUUID = _info.displayUUID }
    }
    var info: MonitorInfo { _info }

    @MainActor fileprivate init(_ info: MonitorInfo) {
        self.displayUUID = info.displayUUID
        self._info = info
        super.init(parent: NilTreeNode.instance, adaptiveWeight: 0, index: 0)
    }

    override func getWeight(_ targetOrientation: Orientation) -> CGFloat {
        info.visibleRectPaddedByOuterGaps.getDimension(targetOrientation)
    }

    override func setWeight(_ targetOrientation: Orientation, _ newValue: CGFloat) {
        die("It's not possible to change weight of Monitor")
    }

    @MainActor static var all: [Monitor] { Array(pointToMonitor.values) }
}

@MainActor private func rearrangeMonitors() {
    forgetAppliedWindowFrames()
    var newMonitorPoints = globalUnsortedMonitorInfos.grouped(by: { $0.rect.topLeftCorner }).mapValues { $0.singleOrNil().orDie() }
    // Every display can be momentarily off during reconfiguration. Keep the known monitors until macOS reports
    // screens again, instead of dropping them all and dying on the empty list below
    if newMonitorPoints.isEmpty { return }

    let oldMain = pointToMonitor[Point(x: 0, y: 0)]
    var oldPointToMonitor = pointToMonitor
    pointToMonitor = [:]

    // Match surviving screens first, even if the main display changed and
    // another monitor now occupies its former origin.
    var newMonitors: [Monitor] = []
    let newIDs = newMonitorPoints.compactMapValues { $0.displayUUID }
    let oldIDs = oldPointToMonitor.compactMapValues { $0.displayUUID }
    for (point, uuid) in newIDs {
        guard newIDs.values.count(where: { $0 == uuid }) == 1 else { continue }
        if let oldPoint = oldIDs.filter({ $0.value == uuid }).keys.singleOrNil() {
            let old = oldPointToMonitor.removeValue(forKey: oldPoint).orDie()
            old._info = newMonitorPoints.removeValue(forKey: point).orDie()
            pointToMonitor[point] = old
        } else if !oldIDs.values.contains(uuid), oldPointToMonitor[point]?.displayUUID != nil || oldPointToMonitor[point] == nil {
            // A replacement can arrive in the same refresh, even at the old
            // corner. Leave its predecessor for the displacement pass below.
            let monitor = Monitor(newMonitorPoints.removeValue(forKey: point).orDie())
            newMonitors.append(monitor)
            pointToMonitor[point] = monitor
        }
    }

    var newPointToClosestOldPoint = [Point: Point]()
    var oldPointToClosestNewPoint = [Point: Point]()

    for point in newMonitorPoints.keys {
        newPointToClosestOldPoint[point] = oldPointToMonitor.keys.minBy { ($0 - point).vectorLength }
    }

    for point in oldPointToMonitor.keys {
        oldPointToClosestNewPoint[point] = newMonitorPoints.keys.minBy { ($0 - point).vectorLength }
    }

    for (newPoint, closestOldPoint) in newPointToClosestOldPoint {
        if oldPointToClosestNewPoint[closestOldPoint] == newPoint { // Closest points of each other
            pointToMonitor[newPoint] = oldPointToMonitor.removeValue(forKey: closestOldPoint)
            pointToMonitor[newPoint].orDie()._info = newMonitorPoints.removeValue(forKey: newPoint).orDie()
        }
    }

    var monitors = oldPointToMonitor.values.sortedBy { $0.info.rect.topLeftCorner.vectorLength } // [Monitor]
    let monitorInfos = newMonitorPoints.values.sortedBy { $0.rect.topLeftCorner.vectorLength } // [MonitorInfo]

    let mainMonitor = pointToMonitor[Point(x: 0, y: 0)] ?? pointToMonitor.first?.value
    while monitors.count > monitorInfos.count, let mainMonitor {
        let monitor = monitors.removeLast()
        for child in monitor.children {
            switch child.nodeCases {
                case .floatingWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosPopupWindowsContainer,
                     .monitor,
                     .tilingContainer,
                     .window,
                     .workspace: illegalChildParentRelation(child: child, parent: monitor)
                case .workspacesContainer(let it):
                    DisplayRecovery.displace(it, from: monitor, to: mainMonitor)
            }
        }
    }

    for j in monitors.indices {
        monitors[j]._info = monitorInfos.getOrNil(atIndex: j).orDie()
        pointToMonitor[monitors[j].info.rect.topLeftCorner] = monitors[j]
    }

    var i = monitors.count
    while let monitorInfo = monitorInfos.getOrNil(atIndex: i) {
        let monitor = Monitor(monitorInfo)
        monitors.append(monitor)
        newMonitors.append(monitor)
        pointToMonitor[monitor.info.rect.topLeftCorner] = monitor
        i += 1
    }

    DisplayRecovery.restore(on: pointToMonitor, newMonitors: newMonitors)
    if let oldMain, let newMain = pointToMonitor[Point(x: 0, y: 0)], pointToMonitor.values.contains(where: { $0 === oldMain }) {
        DisplayRecovery.followMain(from: oldMain, to: newMain)
    }
}

extension MonitorInfo {
    @MainActor var visibleWorkspace: Workspace { // todo revisit this API
        let monitor = toMonitorOrRearrangeMonitors()
        return monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor)
    }

    @MainActor func toMonitorOrRearrangeMonitors() -> Monitor {
        if let existing = pointToMonitor[rect.topLeftCorner] {
            return existing
        }
        rearrangeMonitors() // If monitor configuration changed
        if let existing = DisplayRecovery.resolve(self, in: pointToMonitor) {
            return existing
        }
        let placeholder = Monitor(self)
        pointToMonitor[rect.topLeftCorner] = placeholder
        return placeholder
    }

    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool { // todo revisit this API (new name: setVisibleWorkspace)
        let container = toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        return container.setVisibleWorkspace(workspace)
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        return toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate().bindWorkspace(workspace)
    }
}

@MainActor func gcMonitors() {
    if DisplayRecovery.needsRearrangement(pointToMonitor, current: globalUnsortedMonitorInfos) {
        rearrangeMonitors()
    }
}

/// Replaces the monitors that `monitorInfos` reports in tests and rebuilds the Monitor nodes for them.
/// `nil` restores the single default test monitor
@MainActor func setMonitorInfosForTests(_ infos: [MonitorInfo]?) {
    check(isUnitTest)
    monitorInfosForTests = infos
    rearrangeMonitors()
}
