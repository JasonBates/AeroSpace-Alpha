import Common
import CoreGraphics

/// Per-window state for hiding an inactive workspace off screen. The parking
/// monitor can differ from the one the window should return to.
final class WindowCornerParking {
    private var originalPosition: Point?
    var isHidden: Bool { originalPosition != nil }

    @MainActor
    func hide(_ window: Window, in corner: OptimalHideCorner, on monitor: MonitorInfo?, appId: KnownBundleId?) async throws {
        guard let workspace = window.nodeWorkspace, let destination = monitor ?? window.nodeMonitorInfo else { return }
        let generation = window.nativeGeometryGeneration
        func stillHidden() -> Bool {
            window.lifeStatus == .alive && window.nativeGeometryGeneration == generation &&
                window.nodeWorkspace === workspace && workspace.nodeMonitorInfo != nil && !workspace.isVisible
        }
        guard stillHidden() else { return }
        let alreadyParked = isHidden
        let size: CGSize?
        if alreadyParked {
            size = corner == .bottomLeftCorner ? try await window.getAxSize(.cancellable) : nil
            try checkCancellation(.cancellable)
            guard stillHidden(), isHidden else { return }
        } else {
            // Upstream #2481. The first frame already includes the live width.
            guard let frame = try await window.getAxRect(.cancellable), stillHidden() else { return }
            try checkCancellation(.cancellable)
            size = frame.size
            if !isHidden {
                let source = frame.center.monitorApproximation.rect
                let offset = frame.topLeftCorner - source.topLeftCorner
                originalPosition = Point(x: offset.x / source.width, y: offset.y / source.height)
                if window.isFloating { window.lastFloatingSize = frame.size }
            }
        }
        let point = Self.parkingPoint(in: destination.visibleRect, corner: corner, size: size, appId: appId)
        // The next tiled layout must write even when its target has not changed.
        window.lastAppliedLayoutPhysicalRect = nil
        if !alreadyParked { window.parkedAt = .now }
        window.setAxFrame(point, nil, reason: alreadyParked ? .repark : .hide)
    }

    /// Zoom jumps back on screen with the usual one-point offset (upstream #527).
    private static func parkingPoint(in visible: Rect, corner: OptimalHideCorner, size: CGSize?, appId: KnownBundleId?) -> Point {
        if corner == .bottomLeftCorner, let size {
            let offset = appId == .zoom ? Point.zero : Point(x: 1, y: -1)
            return visible.bottomLeftCorner + offset + Point(x: -size.width, y: 0)
        }
        let offset = appId == .zoom ? Point.zero : Point(x: 1, y: 1)
        return visible.bottomRightCorner - offset
    }

    @MainActor
    func reveal(_ window: Window) {
        guard let originalPosition, let workspace = window.nodeWorkspace, let parent = window.parent else { return }
        // Tiled windows return through normal layout. Only floating windows need a position write.
        if case .floatingWindow = getChildParentRelation(child: window, parent: parent) {
            let rect = workspace.workspaceMonitorInfo.rect
            let size = window.lastFloatingSize ?? .zero
            let x = rect.topLeftX + rect.width * originalPosition.x
            let y = rect.topLeftY + rect.height * originalPosition.y
            let point = Point(
                x: x.coerce(in: rect.minX ... max(rect.minX, rect.maxX - size.width)),
                y: y.coerce(in: rect.minY ... max(rect.minY, rect.maxY - size.height)),
            )
            window.setAxFrame(point, nil, reason: .reveal)
        }
        self.originalPosition = nil
    }
}
