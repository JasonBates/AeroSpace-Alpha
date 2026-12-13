import Common
import Foundation

/// The calculation for a single split ends here. Pair children with regions
/// before traversal so filtering a hidden tile cannot shift its siblings.
struct ContainerAllocation {
    let update: ContainerLayout
    let placements: Zip2Sequence<[TreeNode], [LayoutRegion]>
}

extension TilingContainer {
    @MainActor
    func allocateChildren(in region: LayoutRegion, context: WorkspaceSizing) -> ContainerAllocation {
        // No space is reserved for a pending window. Its detection callback can still move it.
        let adaptive = context.adaptiveLayoutEnabled
        let children = tiledParticipatingChildren(self)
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
        return ContainerAllocation(update: update, placements: zip(children, regions))
    }

    @MainActor
    private func tileAllocation(
        children: [TreeNode],
        cache: AdaptiveLayoutProportionCache,
        context: WorkspaceSizing,
    ) -> ([CGFloat], CGFloat) {
        let dimension = cache.dimension
        let configuredGap = context.resolvedGaps.inner.get(orientation).toDouble()
        var gap = orientation == .h
            ? effectiveHorizontalGap(configuredGap: configuredGap, width: dimension, childCount: children.count)
            : configuredGap
        var weights = context.projectedSplit(
            projectedWeights(children: children, dimension: dimension),
            gap: gap,
            previous: adaptiveLayoutProportionCache,
            next: cache,
        )
        switch orientation {
            case .h:
                weights = context.columnWidths(children, desired: weights, width: dimension, gap: gap)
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
    private func accordionRegions(children: [TreeNode], recent: TreeNode?, region: LayoutRegion, context: WorkspaceSizing) -> [LayoutRegion] {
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
