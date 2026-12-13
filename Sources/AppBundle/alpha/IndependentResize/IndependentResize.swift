import Common
import Foundation

/// Only root columns can change the width of the whole layout. Nested rows share their
/// width with other rows, so they use the normal redistribution instead.
@MainActor
struct IndependentColumn {
    private let sizing: WorkspaceSizing
    private let children: [TreeNode]
    private let index: Int
    private let footprint: TilingFootprint
    private let weights: [CGFloat]
    private let workspaceWidth: CGFloat
    let physicalWidth: CGFloat

    init?(node: TreeNode, parent: TilingContainer, sizing: WorkspaceSizing) {
        guard parent === sizing.workspace.rootTilingContainer, parent.layout == .tiles, parent.orientation == .h,
              adaptiveProportionsAreInitialized(parent), let footprint = parent.tilingFootprint else { return nil }
        let children = tiledParticipatingChildren(parent)
        guard children.count > 1, let index = children.firstIndex(where: { $0 === node }) else { return nil }
        self.sizing = sizing
        self.children = children
        self.index = index
        self.footprint = footprint

        // While a sibling is hidden, stored weights describe the old split. The displayed
        // widths come from the planner, including any resize since the last frame write.
        let projected = children.count != parent.children.count
        workspaceWidth = projected
            ? sizing.workspaceFrame().bounds.width
            : children.sumOfDouble { $0.getWeight(.h) }
        let gap = effectiveHorizontalGap(
            configuredGap: CGFloat(sizing.resolvedGaps.inner.horizontal),
            width: workspaceWidth,
            childCount: children.count,
        )
        let desired = parent.projectedWeights(children: children, dimension: workspaceWidth)
        weights = projected
            ? sizing.columnWidths(children, desired: desired, width: workspaceWidth, gap: gap)
            : desired
        physicalWidth = weights[index] - tileInset(index: index, count: children.count, gap: gap)
    }

    /// At the screen edge, ask the command to try its usual sibling redistribution.
    func resize(to requested: CGFloat) -> Bool {
        let node = children[index]
        let available = sizing.available
        let minimum = minimumTiledPhysicalWidth(
            node,
            minimumWindowWidth: adaptiveMinimumWindowPhysicalWidth(
                availableWidth: available.width,
                config: sizing.adaptive,
            ),
            horizontalGap: CGFloat(sizing.resolvedGaps.inner.horizontal),
        )
        let requestedDiff = max(minimum, requested) - physicalWidth
        let newWidth = min(available.width, workspaceWidth + requestedDiff)
        let diff = newWidth - workspaceWidth
        if requestedDiff > 0, diff <= horizontalGeometryEpsilon { return false }
        guard abs(diff) > horizontalGeometryEpsilon else { return true }

        let root = sizing.workspace.rootTilingContainer
        if children.count != root.children.count {
            // Put intentional changes back into the original visible pool. This preserves
            // the hidden child's share when it becomes visible again.
            var resized = weights
            resized[index] += diff
            root.setResizeWeights(children: children, weights: resized)
        } else {
            node.setWeight(.h, weights[index] + diff)
        }
        let normal = adaptiveWorkspaceRect(available: available, footprint: footprint, config: sizing.adaptive)
        sizing.workspace.adaptiveWidthAdjustment = AdaptiveWidthAdjustment(
            columns: footprint.columns,
            delta: newWidth - normal.width,
        )
        return true
    }
}

extension WorkspaceSizing {
    /// Returning false lets the command fall through to ordinary tile resizing. At the screen
    /// edge an independent resize first falls back to the usual adaptive redistribution.
    func resizeColumn(_ node: TreeNode, in parent: TilingContainer, independent: Bool, requested: (CGFloat) -> CGFloat) -> Bool {
        guard adaptiveLayoutEnabled else { return false }
        let column = independent ? IndependentColumn(node: node, parent: parent, sizing: self) : nil
        guard let current = column?.physicalWidth ?? adaptiveCurrentPhysicalWidth(of: node, in: parent, workspace: workspace) else { return false }
        let width = requested(current)
        if column?.resize(to: width) == true { return true }
        return resizeAdaptiveHorizontally(
            node: node,
            parent: parent,
            requestedPhysicalWidth: width,
            workspace: workspace,
        ) != nil
    }
}
