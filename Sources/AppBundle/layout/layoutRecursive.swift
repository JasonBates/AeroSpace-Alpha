import Foundation
import Common

extension Workspace {
    @MainActor
    func planTiling() -> TilingPlan? {
        guard !isEffectivelyEmpty else { return nil }
        var widthAdjustment = adaptiveWidthAdjustment
        let rect = workspaceMonitorInfo.visibleRectPaddedByOuterGaps
        let adaptiveLayoutEnabled = config.adaptiveLayout.enabled.getValue(for: workspaceMonitorInfo)
        var layoutRect = rect
        if adaptiveLayoutEnabled {
            if let footprint = rootTilingContainer.tilingFootprint {
                layoutRect = adaptiveWorkspaceRect(available: rect, footprint: footprint, config: config.adaptiveLayout)
                if widthAdjustment?.columns != footprint.columns {
                    widthAdjustment = nil
                }
                let width: CGFloat
                if footprint.columns == 1, let loneWindow = loneAdaptiveWindow {
                    // Resize offsets use the configured width. Apply the learned minimum only
                    // after the offset, so it cannot inflate an absolute resize a second time.
                    width = loneWindow.singleWindowWidth(base: layoutRect.width, available: rect.width)
                } else {
                    let horizontalGap = CGFloat(ResolvedGaps(gaps: config.gaps, monitor: workspaceMonitorInfo).inner.horizontal)
                    width = adaptiveExpandedWorkspaceWidth(
                        normalWidth: adaptiveAdjustedNormalWidth(
                            normalWidth: layoutRect.width,
                            availableWidth: rect.width,
                            footprint: footprint,
                        ),
                        availableWidth: rect.width,
                        root: rootTilingContainer,
                        config: config.adaptiveLayout,
                        horizontalGap: horizontalGap,
                    )
                }
                layoutRect = Rect(
                    topLeftX: rect.topLeftX + (rect.width - width) / 2,
                    topLeftY: layoutRect.topLeftY,
                    width: width,
                    height: layoutRect.height,
                )
            }
        } else if shouldApplyAspectRatio(to: rootTilingContainer),
                  let constrainedWidth = config.singleWindowWidth(
                      monitorWidth: workspaceMonitorInfo.width,
                      availableWidth: rect.width,
                      height: rect.height - 1,
                  )
        {
            let loneWindow = rootTilingContainer.hasSingleLeafWindowRecursive
                ? rootTilingContainer.allInhabitedLeafWindowsRecursive.first : nil
            let targetWidth = loneWindow?.singleWindowWidth(base: constrainedWidth, available: rect.width)
                ?? min(constrainedWidth, rect.width)
            if targetWidth < rect.width {
                let xOffset = (rect.width - targetWidth) / 2
                layoutRect = Rect(topLeftX: rect.topLeftX + xOffset, topLeftY: rect.topLeftY, width: targetWidth, height: rect.height)
            }
        }
        if adaptiveLayoutEnabled {
            layoutRect = adaptiveMouseAnchoredWorkspaceRect(
                workspace: self,
                centered: layoutRect,
                available: rect,
            )
        }
        let region = LayoutRegion.workspace(layoutRect)
        let context = LayoutContext(workspace: self, adaptiveLayoutEnabled: adaptiveLayoutEnabled)
        var plan = TilingPlan(region: region, widthAdjustment: widthAdjustment)
        rootTilingContainer.planLayout(in: region, context: context, plan: &plan)
        return plan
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

/// Model inputs are captured and consumed on the main actor in one synchronous pass.
/// The recursive walk neither touches Accessibility nor installs temporary tile weights.
@MainActor
private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    let adaptiveLayoutEnabled: Bool

    init(workspace: Workspace, adaptiveLayoutEnabled: Bool) {
        self.workspace = workspace
        resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo)
        self.adaptiveLayoutEnabled = adaptiveLayoutEnabled
    }
}

struct TilingPlan {
    let region: LayoutRegion
    let widthAdjustment: AdaptiveWidthAdjustment?
    var containers: [ContainerLayout] = []
    var windows: [PlannedTile] = []
}

struct ContainerLayout {
    let container: TilingContainer
    let region: LayoutRegion
    let cache: AdaptiveLayoutProportionCache?
    let weights: [(TreeNode, CGFloat)]
}

struct PlannedTile {
    let window: Window
    let parent: TilingContainer
    let generation: Int
    let revision: Int
    let virtual: Rect
    let placement: TiledPlacement
}

extension TilingContainer {
    @MainActor
    fileprivate func planLayout(in region: LayoutRegion, context: LayoutContext, plan: inout TilingPlan) {
        // No space is reserved for a pending window. Its detection callback can still move it.
        let adaptive = context.adaptiveLayoutEnabled
        let children = adaptive ? adaptiveParticipatingChildren(self) : tiledParticipatingChildren(self)
        let cache = AdaptiveLayoutProportionCache(
            orientation: orientation,
            layout: layout,
            participatingChildren: children.map(ObjectIdentifier.init),
            dimension: region.physical.getDimension(orientation),
            adaptiveLayoutEnabled: adaptive,
        )
        let regions: [LayoutRegion]
        let update: ContainerLayout
        switch layout {
            case .tiles:
                let (weights, gap) = tileAllocation(children: children, cache: cache, context: context)
                regions = region.tiles(axis: orientation, weights: weights, gap: gap, adaptive: adaptive)
                // Invisible children retain their logical share. Their siblings only borrow it
                // for display, so neither the stored weights nor the reference topology changes.
                let preserve = children.count != self.children.count
                update = ContainerLayout(
                    container: self,
                    region: region,
                    cache: preserve ? nil : cache,
                    weights: preserve ? [] : Array(zip(children, weights)),
                )
            case .accordion:
                let recent = mostRecentInhabitedChild
                regions = recent == nil ? [] : accordionRegions(children: children, recent: recent, region: region, context: context)
                update = ContainerLayout(container: self, region: region, cache: recent == nil ? nil : cache, weights: [])
        }
        plan.containers.append(update)
        for (child, childRegion) in zip(children, regions) {
            if let container = child as? TilingContainer {
                container.planLayout(in: childRegion, context: context, plan: &plan)
            } else if let window = child as? Window, window.canApplyLayout {
                let fullscreen = window.isFullscreen && window === context.workspace.rootTilingContainer.mostRecentNonEmptyWindowRecursive
                plan.windows.append(PlannedTile(
                    window: window,
                    parent: self,
                    generation: window.nativeGeometryGeneration,
                    revision: window.frameWriteRevision,
                    virtual: childRegion.virtual,
                    placement: TiledPlacement(
                        tile: childRegion.physical,
                        focus: FocusMode.shared.frame(for: window, in: context.workspace),
                        fullscreen: fullscreen ? window.fullscreenFrame(in: context.workspace) : nil,
                    ),
                ))
            }
        }
    }

    @MainActor
    private func tileAllocation(
        children: [TreeNode],
        cache: AdaptiveLayoutProportionCache,
        context: LayoutContext,
    ) -> ([CGFloat], CGFloat) {
        let dimension = cache.dimension
        let configuredGap = context.resolvedGaps.inner.get(orientation).toDouble()
        var gap = orientation == .h
            ? adaptiveEffectiveHorizontalGap(configuredGap: configuredGap, width: dimension, childCount: children.count)
            : configuredGap
        var weights = projectedWeights(children: children, dimension: dimension)
        let previous = adaptiveLayoutProportionCache
        if cache.adaptiveLayoutEnabled || previous?.adaptiveLayoutEnabled == true {
            let resized = previous?.orientation == cache.orientation && previous?.layout == cache.layout &&
                previous?.participatingChildren == cache.participatingChildren && previous?.dimension != dimension
            weights = adaptiveTileWeights(weights, dimension: dimension, gap: gap, sameChildrenResized: resized)
        }

        switch orientation {
            case .h:
                let floor = context.adaptiveLayoutEnabled
                    ? adaptiveMinimumWindowPhysicalWidth(
                        availableWidth: context.workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps.width,
                        config: config.adaptiveLayout,
                    ) : 1
                let minimums = children.count > 1 ? children.map {
                    adaptiveMinimumPhysicalWidth($0, minimumWindowWidth: floor, horizontalGap: gap)
                } : []
                weights = horizontalTileWeights(
                    desired: weights,
                    minimums: minimums,
                    width: dimension,
                    gap: gap,
                    adaptive: context.adaptiveLayoutEnabled,
                )
            case .v:
                let allocation = verticalAllocationPlan(
                    children: children,
                    height: dimension,
                    configuredGap: configuredGap,
                    minimumWindowHeight: CGFloat(config.minimumWindowHeight),
                )
                gap = allocation.gap
                weights = allocateRawHeights(
                    desired: weights,
                    minimumPhysicalHeights: allocation.minimumPhysicalHeights,
                    height: dimension,
                    gap: gap,
                )
        }
        let delta = (dimension - weights.reduce(0, +)).div(children.count) ?? 0
        return (weights.map { $0 + delta }, gap)
    }

    @MainActor
    private func accordionRegions(children: [TreeNode], recent: TreeNode?, region: LayoutRegion, context: LayoutContext) -> [LayoutRegion] {
        let index = children.firstIndex { $0 === recent } ?? 0
        return children.indices.map { i in
            let (leading, trailing) = orientation == .h
                ? accordionPadding(index: i, count: children.count, recent: index, padding: CGFloat(config.accordionPadding))
                : effectiveAccordionVerticalPadding(
                    self,
                    children: children,
                    index: i,
                    height: region.physical.height,
                    verticalGap: CGFloat(context.resolvedGaps.inner.vertical),
                )
            return region.accordion(axis: orientation, leading: leading, trailing: trailing)
        }
    }
}

extension Window {
    @MainActor var canApplyLayout: Bool {
        lifeStatus == .alive && !isAwaitingOnWindowDetected && windowId != currentlyManipulatedWithMouseWindowId
    }

    @MainActor
    func fullscreenFrame(in workspace: Workspace) -> Rect {
        noOuterGapsInFullscreen
            ? workspace.workspaceMonitorInfo.visibleRect
            : workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    }
}
