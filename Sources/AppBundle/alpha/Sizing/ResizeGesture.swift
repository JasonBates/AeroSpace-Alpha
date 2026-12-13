import Common
import Foundation

private let dragThreshold: CGFloat = 5
private let geometryEpsilon: CGFloat = 0.000_001

/// Capture the model that owns the baseline. Replaying one axis of a corner
/// drag after the other becomes stale could resize completely different siblings.
// periphery:ignore - synthesized equality checks every baseline input before reusing a drag
private struct ResizeContext: Equatable {
    let generation: Int
    let workspace: ObjectIdentifier
    let monitorId: Int
    let available: Rect
    let adaptiveEnabled: Bool
    let oneColumnWidthPercent: Int
    let twoColumnWidthPercent: Int
    let singleRowHeightPercent: Int
    let minimumWindowWidthPercent: Int
    let horizontalGap: Int
    let verticalGap: Int
    let minimumHeight: Int
    let accordionPadding: Int
    let topology: [AdaptiveTopologyItem]

    @MainActor
    init(window: Window, workspace: Workspace) {
        let sizing = WorkspaceSizing(workspace)
        generation = window.nativeGeometryGeneration
        self.workspace = ObjectIdentifier(workspace)
        monitorId = workspace.workspaceMonitorInfo.monitorAppKitNsScreenScreensId
        available = sizing.available
        adaptiveEnabled = sizing.adaptiveLayoutEnabled
        oneColumnWidthPercent = sizing.adaptive.oneColumnWidthPercent
        twoColumnWidthPercent = sizing.adaptive.twoColumnWidthPercent
        singleRowHeightPercent = sizing.adaptive.singleRowHeightPercent
        minimumWindowWidthPercent = sizing.adaptive.minimumWindowWidthPercent
        horizontalGap = sizing.resolvedGaps.inner.horizontal
        verticalGap = sizing.resolvedGaps.inner.vertical
        minimumHeight = config.minimumWindowHeight
        accordionPadding = config.accordionPadding
        topology = adaptiveTopologySignature(workspace.rootTilingContainer)
    }
}

private struct DragEdge {
    let direction: CardinalDirection
    let baseline: Rect

    init(axis: Orientation, baseline: Rect, observed: Rect) {
        self.baseline = baseline
        switch axis {
            case .h: direction = abs(baseline.minX - observed.minX) > abs(observed.maxX - baseline.maxX) ? .left : .right
            case .v: direction = abs(baseline.minY - observed.minY) > abs(observed.maxY - baseline.maxY) ? .up : .down
        }
    }

    func delta(_ rect: Rect) -> CGFloat {
        switch direction {
            case .left: baseline.minX - rect.minX
            case .right: rect.maxX - baseline.maxX
            case .up: baseline.minY - rect.minY
            case .down: rect.maxY - baseline.maxY
        }
    }

    /// A refused frame can be reported again, including during a drag along
    /// the other axis. Suppress only the repeated correction for this axis.
    // periphery:ignore - synthesized equality compares both observed and accepted geometry
    struct Correction: Equatable {
        let observed: CGFloat
        let size: CGFloat
        let accepted: CGFloat
        let acceptedSize: CGFloat
    }

    func clamp(_ rect: inout Rect, to accepted: CGFloat, previous: inout Correction?) -> Bool {
        guard abs(delta(rect) - accepted) > geometryEpsilon else {
            previous = nil
            return false
        }
        let attempt: Correction
        if direction.orientation == .h {
            let width = max(1, baseline.width + accepted)
            let x = direction == .left ? baseline.maxX - width : baseline.minX
            attempt = Correction(observed: rect.minX, size: rect.width, accepted: x, acceptedSize: width)
            rect.topLeftX = x
            rect.width = width
        } else {
            let height = max(geometryEpsilon, baseline.height + accepted)
            let y = direction == .up ? baseline.maxY - height : baseline.minY
            attempt = Correction(observed: rect.minY, size: rect.height, accepted: y, acceptedSize: height)
            rect.topLeftY = y
            rect.height = height
        }
        guard previous != attempt else { return false }
        previous = attempt
        return true
    }
}

@MainActor
private struct AdaptiveColumnDrag {
    let target: TileResizeTarget
    let edge: DragEdge
    let anchor: WorkspaceResizeAnchor
    let widthLimit: CGFloat
    let workspaceLimit: CGFloat
    let weights: [AdaptiveWeightSnapshot]

    init?(window: Window, workspace: Workspace, edge: DragEdge, available: Rect) {
        guard let target = TileResizeTarget.nearest(to: window, axis: .h, liveOnly: false),
              let frame = target.node.lastAppliedLayoutPhysicalRect,
              let bounds = workspace.lastAppliedLayoutPhysicalRect,
              adaptiveProportionsAreInitialized(workspace.rootTilingContainer) else { return nil }
        self.target = target
        self.edge = edge
        let left = edge.direction == .left
        let position = AdaptiveHorizontalResizeAnchor(
            edge: left ? .maxX : .minX,
            fixedTargetEdge: left ? frame.maxX : frame.minX,
            baselineTargetWidth: frame.width,
        )
        anchor = WorkspaceResizeAnchor(target: ObjectIdentifier(target.node), position: position)
        widthLimit = left ? frame.maxX - available.minX : available.maxX - frame.minX
        workspaceLimit = left ? bounds.maxX - available.minX : available.maxX - bounds.minX
        weights = adaptiveWeightSnapshot(workspace.rootTilingContainer)
    }

    func apply(_ observed: Rect, in workspace: Workspace) -> CGFloat? {
        restoreAdaptiveWeightSnapshot(weights)
        let width = anchor.position.baselineTargetWidth
        let result = resizeAdaptiveHorizontally(
            node: target.node,
            parent: target.parent,
            requestedPhysicalWidth: min(widthLimit, width + edge.delta(observed)),
            workspace: workspace,
            maximumWorkspaceWidth: workspaceLimit,
            anchor: anchor.position,
        )
        return result.map { $0.acceptedPhysicalWidth - width }
    }
}

@MainActor
private struct OrdinaryColumnDrag {
    let split: ColumnSplit
    let nested: [ColumnSplit]

    init?(window: Window, direction: CardinalDirection) {
        guard let target = TileResizeTarget.adjacent(to: window, toward: direction) else { return nil }
        split = ColumnSplit(target, donors: .toward(direction))
        // A one-child horizontal split between the dragged window and its
        // divider must follow the enclosing column, without borrowing twice.
        nested = window.parentsWithSelf.prefix(while: { $0 !== target.node }).compactMap { node in
            guard let parent = node.parent as? TilingContainer, parent.orientation == .h, parent.layout == .tiles else { return nil }
            return ColumnSplit(TileResizeTarget(node: node, parent: parent), donors: .toward(direction))
        }
    }

    func apply(_ delta: CGFloat) {
        guard split.apply(.change(delta)) else { return }
        for column in nested { column.moveTarget(by: delta) }
    }
}

/// Gesture-local baselines disappear on release. No state is attached to tree
/// nodes and the input adapter owns all reads and writes of native frames.
@MainActor
final class ResizeGesture {
    let window: Window
    private var context: ResizeContext?
    private var adaptive: AdaptiveColumnDrag?
    private var left: OrdinaryColumnDrag?
    private var right: OrdinaryColumnDrag?
    private var vertical: DragEdge?
    private var row: RowResize?
    private var horizontalCorrection: DragEdge.Correction?
    private var verticalCorrection: DragEdge.Correction?
    private var invalidated = false

    init(_ window: Window) {
        self.window = window
    }

    func anchor(for workspace: Workspace) -> WorkspaceResizeAnchor? {
        guard !invalidated, let adaptive, window.nodeWorkspace === workspace,
              context == ResizeContext(window: window, workspace: workspace) else { return nil }
        return adaptive.anchor
    }

    /// Return the corrections in axis order. The vertical correction must
    /// include any horizontal clamp even when a repeated write was suppressed.
    func apply(_ observed: Rect, baseline: Rect, in workspace: Workspace) -> [Rect] {
        guard !invalidated, window.nodeWorkspace === workspace else { return [] }
        let current = ResizeContext(window: window, workspace: workspace)
        if let context, context != current {
            invalidated = true
            return []
        }
        var corrections: [Rect] = []
        var rect = observed
        if current.adaptiveEnabled, adaptive == nil {
            let edge = DragEdge(axis: .h, baseline: baseline, observed: rect)
            if abs(edge.delta(rect)) > dragThreshold {
                adaptive = AdaptiveColumnDrag(window: window, workspace: workspace, edge: edge, available: current.available)
            }
        }
        if let adaptive {
            guard let accepted = adaptive.apply(rect, in: workspace) else {
                invalidated = true
                return []
            }
            if adaptive.edge.clamp(&rect, to: accepted, previous: &horizontalCorrection) { corrections.append(rect) }
        } else {
            let leftDelta = baseline.minX - rect.minX
            let rightDelta = rect.maxX - baseline.maxX
            if left == nil, abs(leftDelta) > dragThreshold { left = OrdinaryColumnDrag(window: window, direction: .left) }
            if right == nil, abs(rightDelta) > dragThreshold { right = OrdinaryColumnDrag(window: window, direction: .right) }
            // Replay an established edge all the way back to zero.
            left?.apply(leftDelta)
            right?.apply(rightDelta)
        }

        if vertical == nil {
            let edge = DragEdge(axis: .v, baseline: baseline, observed: rect)
            if abs(edge.delta(rect)) > dragThreshold {
                vertical = edge
                if let target = TileResizeTarget.adjacent(to: window, toward: edge.direction) {
                    row = RowResize(target, in: workspace, donors: .toward(edge.direction))
                }
            }
        }
        if let vertical {
            // Outer workspace edges cannot move.
            let accepted: CGFloat? = if let row { row.apply(.change(vertical.delta(rect)), in: workspace) } else { 0 }
            if let accepted, vertical.clamp(&rect, to: accepted, previous: &verticalCorrection) { corrections.append(rect) }
        }
        // Ignore noise before a divider is engaged. Once active, both axes
        // share one immutable model snapshot until release.
        if context == nil, adaptive != nil || left != nil || right != nil || vertical != nil { context = current }
        return corrections
    }
}
