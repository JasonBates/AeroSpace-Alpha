import Common

extension Workspace {
    @MainActor
    func planTiling(anchor: WorkspaceResizeAnchor? = nil, excluding draggedWindow: OpaqueWindowId? = nil) -> TilingPlan? {
        guard !isEffectivelyEmpty else { return nil }
        let context = WorkspaceSizing(self)
        var plan = TilingPlan(context, anchor: anchor, excluding: draggedWindow)
        rootTilingContainer.planLayout(in: plan.region, context: context, plan: &plan)
        return plan
    }
}

extension TilingContainer {
    /// Preserve parent-before-child order for both geometry updates and frame writes.
    @MainActor
    fileprivate func planLayout(in region: LayoutRegion, context: WorkspaceSizing, plan: inout TilingPlan) {
        let allocation = allocateChildren(in: region, context: context)
        plan.containers.append(allocation.update)
        for (child, childRegion) in allocation.placements {
            if let container = child as? TilingContainer {
                container.planLayout(in: childRegion, context: context, plan: &plan)
            } else if let window = child as? Window {
                plan.append(window, parent: self, region: childRegion, workspace: context.workspace)
            }
        }
    }
}
