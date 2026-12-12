import Common
import Foundation

/// `resize --independent` widens or narrows one column and leaves its siblings alone, so the layout
/// as a whole ends up wider or narrower than `adaptiveWorkspaceRect` makes it. The difference is kept
/// here. It belongs to the column count it was made for: a layout with more or fewer columns starts
/// from its normal width again.
struct AdaptiveWidthAdjustment: Equatable {
    let columns: Int
    let delta: CGFloat
}

extension Workspace {
    /// The width of `adaptiveWorkspaceRect`, changed by this workspace's `adaptiveWidthAdjustment`
    @MainActor
    func adaptiveAdjustedNormalWidth(normalWidth: CGFloat, availableWidth: CGFloat, footprint: TilingFootprint) -> CGFloat {
        guard let adjustment = adaptiveWidthAdjustment, adjustment.columns == footprint.columns else { return normalWidth }
        return min(availableWidth, max(min(1, availableWidth), normalWidth + adjustment.delta))
    }
}

/// `resize --independent`: changes the width of `node` and lets the whole layout grow or shrink by
/// the same amount, so the siblings keep their widths. The layout stays centred, and keeps its new
/// width until the number of columns changes or `balance-sizes` runs.
///
/// Returns nil when the siblings can't be left alone: the layout already reaches both edges of the
/// monitor, or `parent` isn't the root container (a nested row shares its width with the other rows).
/// The caller then resizes the usual way.
@MainActor
@discardableResult
func resizeIndependentColumn(
    node: TreeNode,
    parent: TilingContainer,
    currentWidth: CGFloat,
    requestedPhysicalWidth: CGFloat,
    workspace: Workspace,
) -> AdaptiveHorizontalResizeResult? {
    guard parent === workspace.rootTilingContainer, parent.layout == .tiles, parent.orientation == .h else { return nil }
    guard adaptiveProportionsAreInitialized(parent) else { return nil }
    let children = tiledParticipatingChildren(parent)
    guard children.count > 1, let footprint = parent.tilingFootprint else { return nil }

    let available = workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    let configuredGap = CGFloat(ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo).inner.horizontal)
    let targetMinimum = minimumTiledPhysicalWidth(
        node,
        minimumWindowWidth: adaptiveMinimumWindowPhysicalWidth(
            availableWidth: available.width,
            config: config.adaptiveLayout,
        ),
        horizontalGap: configuredGap,
    )
    // The weights are the intended raw widths, so their sum is the layout's width even before the next layout pass
    let currentWorkspaceWidth = CGFloat(children.sumOfDouble { $0.getWeight(.h) })
    let requestedDiff = max(targetMinimum, requestedPhysicalWidth) - currentWidth
    let newWorkspaceWidth = min(available.width, currentWorkspaceWidth + requestedDiff)
    let diff = newWorkspaceWidth - currentWorkspaceWidth
    if requestedDiff > 0, diff <= horizontalGeometryEpsilon { return nil }
    guard abs(diff) > horizontalGeometryEpsilon else {
        return AdaptiveHorizontalResizeResult(acceptedPhysicalWidth: currentWidth)
    }

    node.setWeight(.h, node.getWeight(.h) + diff)
    let normalWidth = adaptiveWorkspaceRect(
        available: available,
        footprint: footprint,
        config: config.adaptiveLayout,
    ).width
    workspace.adaptiveWidthAdjustment = AdaptiveWidthAdjustment(
        columns: footprint.columns,
        delta: newWorkspaceWidth - normalWidth,
    )
    return AdaptiveHorizontalResizeResult(acceptedPhysicalWidth: currentWidth + diff)
}
