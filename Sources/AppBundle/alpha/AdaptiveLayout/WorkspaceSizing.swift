import Common
import Foundation

/// Resolve monitor-dependent sizing once for a synchronous layout or resize operation.
/// The same configured base width is used for a single tile and for its resize offset.
@MainActor
struct WorkspaceSizing {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    let adaptiveLayoutEnabled: Bool
    private let available: Rect
    private let monitorWidth: CGFloat
    private let adaptive: AdaptiveLayoutConfig

    init(_ workspace: Workspace) {
        self.workspace = workspace
        let monitor = workspace.workspaceMonitorInfo
        available = monitor.visibleRectPaddedByOuterGaps
        monitorWidth = monitor.width
        resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: monitor)
        adaptive = config.adaptiveLayout
        adaptiveLayoutEnabled = adaptive.enabled.getValue(for: monitor)
    }

    private var configuredWidth: CGFloat? {
        config.singleWindowWidth(monitorWidth: monitorWidth, availableWidth: available.width, height: available.height - 1)
    }

    func baseWidth(for window: Window) -> CGFloat? {
        if adaptiveLayoutEnabled {
            guard workspace.loneAdaptiveWindow === window else { return nil }
            return adaptiveWorkspaceRect(available: available, footprint: TilingFootprint(columns: 1, rows: 1), config: adaptive).width
        }
        let root = workspace.rootTilingContainer
        guard root.hasSingleLeafWindowRecursive, root.allInhabitedLeafWindowsRecursive.first === window else { return nil }
        return configuredWidth
    }

    func workspaceFrame() -> (bounds: Rect, adjustment: AdaptiveWidthAdjustment?) {
        let root = workspace.rootTilingContainer
        let adjustment = workspace.adaptiveWidthAdjustment
        guard adaptiveLayoutEnabled else {
            guard shouldApplyAspectRatio(to: root), let width = configuredWidth else { return (available, adjustment) }
            let lone = root.hasSingleLeafWindowRecursive ? root.allInhabitedLeafWindowsRecursive.first : nil
            let target = lone?.singleWindowWidth(base: width, available: available.width) ?? min(width, available.width)
            return (centered(width: target, in: available), adjustment)
        }

        var bounds = available
        var retained = adjustment
        if let footprint = root.tilingFootprint {
            let base = adaptiveWorkspaceRect(available: available, footprint: footprint, config: adaptive)
            if adjustment?.columns != footprint.columns { retained = nil }
            let width: CGFloat = if footprint.columns == 1, let lone = workspace.loneAdaptiveWindow {
                // Apply the learned minimum after the offset so it cannot inflate an absolute resize twice.
                lone.singleWindowWidth(base: base.width, available: available.width)
            } else {
                adaptiveExpandedWorkspaceWidth(
                    normalWidth: workspace.adaptiveAdjustedNormalWidth(
                        normalWidth: base.width,
                        availableWidth: available.width,
                        footprint: footprint,
                    ),
                    availableWidth: available.width,
                    root: root,
                    config: adaptive,
                    horizontalGap: CGFloat(resolvedGaps.inner.horizontal),
                )
            }
            bounds = centered(width: width, in: base)
        }
        return (adaptiveMouseAnchoredWorkspaceRect(workspace: workspace, centered: bounds, available: available), retained)
    }

    private func centered(width: CGFloat, in frame: Rect) -> Rect {
        Rect(
            topLeftX: available.minX + (available.width - width) / 2,
            topLeftY: frame.minY,
            width: width,
            height: frame.height,
        )
    }

    func projectedSplit(_ weights: [CGFloat], gap: CGFloat, previous: AdaptiveLayoutProportionCache?, next: AdaptiveLayoutProportionCache) -> [CGFloat] {
        guard adaptiveLayoutEnabled || previous?.adaptiveLayoutEnabled == true else { return weights }
        let resized = previous?.orientation == next.orientation && previous?.layout == next.layout &&
            previous?.participatingChildren == next.participatingChildren && previous?.dimension != next.dimension
        return adaptiveTileWeights(weights, dimension: next.dimension, gap: gap, sameChildrenResized: resized)
    }

    func columnWidths(_ children: [TreeNode], desired: [CGFloat], width: CGFloat, gap: CGFloat) -> [CGFloat] {
        guard children.count > 1 else { return desired }
        let floor = adaptiveLayoutEnabled
            ? adaptiveMinimumWindowPhysicalWidth(availableWidth: available.width, config: adaptive)
            : 1
        let minimums = children.map { minimumTiledPhysicalWidth($0, minimumWindowWidth: floor, horizontalGap: gap) }
        guard adaptiveLayoutEnabled else {
            return horizontalTileWeights(desired: desired, minimums: minimums, width: width, gap: gap)
        }
        return adaptiveRawAllocation(
            desiredRawWidths: desired,
            minimumPhysicalWidths: minimums,
            gapInsets: children.indices.map { tileInset(index: $0, count: children.count, gap: gap) },
            total: width,
        )
    }

    /// Returning false lets the command fall through to ordinary tile resizing. At the screen
    /// edge an independent resize first falls back to the usual adaptive redistribution.
    func resizeColumn(_ node: TreeNode, in parent: TilingContainer, independent: Bool, requested: (CGFloat) -> CGFloat) -> Bool {
        guard adaptiveLayoutEnabled,
              let current = adaptiveCurrentPhysicalWidth(of: node, in: parent, workspace: workspace)
        else { return false }
        let width = requested(current)
        if independent,
           resizeIndependentColumn(
               node: node,
               parent: parent,
               currentWidth: current,
               requestedPhysicalWidth: width,
               workspace: workspace,
           ) != nil
        {
            return true
        }
        return resizeAdaptiveHorizontally(
            node: node,
            parent: parent,
            requestedPhysicalWidth: width,
            workspace: workspace,
        ) != nil
    }
}

@MainActor
private func shouldApplyAspectRatio(to root: TilingContainer) -> Bool {
    if root.hasSingleLeafWindowRecursive { return true }
    let accordion: TilingContainer
    if root.layout == .accordion {
        accordion = root
    } else if root.children.count == 1,
              let child = root.children.first as? TilingContainer,
              child.layout == .accordion
    {
        accordion = child
    } else {
        return false
    }
    return accordion.children.allSatisfy { $0 is Window }
        && config.applyAspectToAccordion.matches(accordion.orientation)
}
