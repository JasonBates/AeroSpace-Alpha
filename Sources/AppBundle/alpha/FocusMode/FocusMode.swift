import Common
import Foundation

/// A visual override only. The workspace tree and its tile weights stay intact.
@MainActor
final class FocusMode {
    static let shared = FocusMode()
    nonisolated static let minimumHeight: CGFloat = 600

    /// Commit the identity and its optional restore frame together, after validating any AX read.
    private struct Target {
        let windowId: OpaqueWindowId
        let workspaceName: String
        let stayOnMonitor: Bool
        let floating: (frame: Rect, generation: Int)?
    }

    private var target: Target?
    private var revision = 0

    var isActive: Bool { target != nil }
    var workspaceName: String? { target?.workspaceName }
    var windowId: OpaqueWindowId? { target?.windowId }

    func start(window: Window, workspace: Workspace, stayOnMonitor: Bool = false) async -> Bool {
        revision += 1
        let request = revision
        guard let next = await capture(window, workspace: workspace, stayOnMonitor: stayOnMonitor),
              revision == request else { return false }
        target = next
        return true
    }

    func stop() {
        revision += 1
        restoreFloatingWindow()
        target = nil
        FocusDimmer.shared.hide()
    }

    func stopForFullscreen() {
        // Fullscreen can win while start() is awaiting the initial floating frame.
        if isActive { stop() } else { revision += 1 }
    }

    func followsFocus(from source: Workspace, direction: CardinalDirection) -> Bool {
        guard let target else { return false }
        return !target.stayOnMonitor && direction.orientation == .h && source.name == target.workspaceName && source.isVisible
    }

    /// Only an explicit horizontal focus command can carry the overlay to a different workspace.
    /// Normal layout refreshes still end the mode on workspace switches.
    func syncWithFocus(allowMonitorCrossing: Bool = false) async {
        guard let target else { return }
        let workspace = globalFocus.workspace
        guard workspace.name == target.workspaceName || (allowMonitorCrossing && workspace.isVisible),
              let window = globalFocus.windowOrNil,
              window.isFloating || window.parent is TilingContainer
        else {
            stop()
            return
        }
        if target.windowId == window.windowId {
            // A replacement native tab has its own geometry. Never restore the previous tab's frame.
            if let floating = target.floating, floating.generation != window.nativeGeometryGeneration { stop() }
            return
        }
        let request = revision
        let next = await capture(window, workspace: workspace, stayOnMonitor: target.stayOnMonitor)
        guard revision == request else { return }
        guard let next else {
            stop()
            return
        }
        restoreFloatingWindow()
        revision += 1
        self.target = next
    }

    private func capture(_ window: Window, workspace: Workspace, stayOnMonitor: Bool) async -> Target? {
        let generation = window.nativeGeometryGeneration
        let parent = window.parent
        let floating: (frame: Rect, generation: Int)?
        if window.isFloating {
            guard let frame = try? await window.getAxRect(.nonCancellable) else { return nil }
            floating = (frame, generation)
        } else {
            floating = nil
        }
        guard window.isBound, window.lifeStatus == .alive, window.nativeGeometryGeneration == generation,
              window.parent === parent, window.nodeWorkspace === workspace,
              globalFocus.workspace === workspace, globalFocus.windowOrNil === window,
              window.isFloating || window.parent is TilingContainer else { return nil }
        return Target(windowId: window.windowId, workspaceName: workspace.name, stayOnMonitor: stayOnMonitor, floating: floating)
    }

    func frame(for window: Window, in workspace: Workspace) -> Rect? {
        guard let target, window.lifeStatus == .alive, target.workspaceName == workspace.name, target.windowId == window.windowId else { return nil }
        if let floating = target.floating, floating.generation != window.nativeGeometryGeneration { return nil }
        let geometry = baseGeometry(for: workspace)
        let width = window.singleWindowWidth(base: geometry.frame.width, available: geometry.available.width)
        return geometry.adjustedFrame(width: width, heightAdjustment: window.focusModeHeightAdjustment)
    }

    func baseGeometry(for workspace: Workspace) -> FocusModeBaseGeometry {
        let monitor = destinationMonitor(for: workspace.workspaceMonitorInfo, among: globalUnsortedMonitorInfos)
        let available = monitor.visibleRectPaddedByOuterGaps
        let adaptive = config.adaptiveLayout.enabled.getValue(for: monitor)
        let preferredWidth = adaptive ? nil : config.singleWindowWidth(
            monitorWidth: monitor.width, availableWidth: available.width, height: max(0, available.height - 1),
        )
        return FocusModeBaseGeometry(
            monitor: monitor, available: available, adaptiveLayout: adaptive ? config.adaptiveLayout : nil, preferredWidth: preferredWidth,
        )
    }

    func destinationMonitor(for source: MonitorInfo, among available: [MonitorInfo]) -> MonitorInfo {
        FocusModeBaseGeometry.destination(for: source, among: available, stayOnMonitor: target?.stayOnMonitor ?? false)
    }

    private var activeFrame: Rect? {
        guard let windowId, let window = Window.get(byId: windowId), let workspace = window.nodeWorkspace else { return nil }
        return frame(for: window, in: workspace)
    }

    func refreshBackdrop() {
        if let activeFrame {
            FocusDimmer.shared.show(around: activeFrame)
        } else {
            FocusDimmer.shared.hide()
        }
    }

    func containsFocusedWindow(at point: Point) -> Bool {
        activeFrame?.contains(point) == true
    }

    func stopIfClickedOutside(at point: @autoclosure () -> Point) -> Bool {
        guard isActive, !containsFocusedWindow(at: point()) else { return false }
        stop()
        return true
    }

    private func restoreFloatingWindow() {
        guard let target, let floating = target.floating,
              let window = Window.get(byId: target.windowId),
              window.nativeGeometryGeneration == floating.generation,
              window.lifeStatus == .alive,
              window.isFloating,
              window.nodeWorkspace != nil
        else { return }
        // A workspace move can end Focus Mode after rebinding the window. Restore its frame
        // before the destination layout translates it to its monitor or parks it off screen.
        window.setAxFrame(floating.frame.topLeftCorner, floating.frame.size, reason: .focusMode)
    }
}
