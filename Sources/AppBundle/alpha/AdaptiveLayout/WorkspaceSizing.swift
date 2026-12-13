import Common
import Foundation

/// The opposite edge of a resized column remains stationary while the workspace changes width.
struct WorkspaceResizeAnchor {
    let target: ObjectIdentifier
    let position: AdaptiveHorizontalResizeAnchor
}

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

/// Resolve monitor-dependent sizing once for a synchronous layout or resize operation.
/// The same configured base width is used for a single tile and for its resize offset.
@MainActor
struct WorkspaceSizing {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    let adaptiveLayoutEnabled: Bool
    let available: Rect
    private let monitorWidth: CGFloat
    let adaptive: AdaptiveLayoutConfig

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

    func workspaceFrame(anchor: WorkspaceResizeAnchor? = nil) -> (bounds: Rect, adjustment: AdaptiveWidthAdjustment?) {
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
        if let anchor, let relative = adaptiveRelativeHorizontalRect(
            of: anchor.target,
            in: root,
            width: bounds.width,
            configuredHorizontalGap: CGFloat(resolvedGaps.inner.horizontal),
        ) {
            let fixed = anchor.position
            let x = fixed.fixedTargetEdge - (fixed.edge == .maxX ? relative.maxX : relative.minX)
            bounds.topLeftX = x.coerce(in: available.minX ... max(available.minX, available.maxX - bounds.width))
        }
        return (bounds, retained)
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

extension TreeNode {
    var hasSingleLeafWindowRecursive: Bool {
        var found = false
        func visit(_ node: TreeNode) -> Bool {
            if let window = node as? Window {
                if window.lifeStatus != .alive { return true }
                if found { return false }
                found = true
                return true
            }
            return node.children.allSatisfy { visit($0) }
        }
        return visit(self) && found
    }
}
