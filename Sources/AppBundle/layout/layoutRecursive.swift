import AppKit
import Common

extension Workspace {
    @MainActor
    func layoutWorkspace() async throws { // todo revisit API
        if isEffectivelyEmpty {
            adaptiveWidthAdjustment = nil
            return
        }
        let rect = workspaceMonitorInfo.visibleRectPaddedByOuterGaps
        // If monitors are aligned vertically and the monitor below has smaller width, then macOS may not allow the
        // window on the upper monitor to take full width. rect.height - 1 resolves this problem
        // But I also faced this problem in monitors horizontal configuration. ¯\_(ツ)_/¯
        let adaptiveLayoutEnabled = config.adaptiveLayout.enabled.getValue(for: workspaceMonitorInfo)
        var layoutRect = rect
        if adaptiveLayoutEnabled {
            if let footprint = rootTilingContainer.tilingFootprint {
                layoutRect = adaptiveWorkspaceRect(available: rect, footprint: footprint, config: config.adaptiveLayout)
                if adaptiveWidthAdjustment?.columns != footprint.columns {
                    adaptiveWidthAdjustment = nil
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
        try await layoutRecursive(
            layoutRect.topLeftCorner,
            width: layoutRect.width,
            height: layoutRect.height - 1,
            virtual: layoutRect,
            LayoutContext(self, adaptiveLayoutEnabled: adaptiveLayoutEnabled),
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
    @MainActor
    fileprivate func layoutRecursive(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        let physicalRect = Rect(topLeftX: point.x, topLeftY: point.y, width: width, height: height)
        switch nodeCases {
            case .monitor(let it):
                try await it.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: it)
                    .layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .workspacesContainer: die()
            case .workspace(let workspace):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                try await workspace.rootTilingContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
                try await workspace.floatingWindowsContainer.layoutRecursive(point, width: width, height: height, virtual: virtual, context)
            case .floatingWindowsContainer(let container):
                let windows = container.children.filterIsInstance(of: Window.self).filter { !$0.isAwaitingOnWindowDetected && $0.lifeStatus == .alive }
                // todo make it parallel among different workspaces. Get rid of 'try await'
                let cm = CancellationMode.cancellable
                let rects = try await windows.mapConcurrentlyOnMain(cm) { window in
                    let generation = window.nativeGeometryGeneration
                    let revision = window.frameWriteRevision
                    return (generation, revision, try await window.getAxRect(cm))
                }
                for (window, (generation, revision, windowRect)) in zip(windows, rects) {
                    guard window.frameWriteRevision == revision else { continue }
                    guard window.nativeGeometryGeneration == generation, window.parent === container,
                          window.lifeStatus == .alive, !window.isAwaitingOnWindowDetected else { continue }
                    window.lastAppliedLayoutPhysicalRect = nil
                    window.lastAppliedLayoutVirtualRect = nil
                    if window.windowId == currentlyManipulatedWithMouseWindowId { continue }
                    window.layoutFloatingWindow(context, windowRect)
                }
            case .window(let window):
                if window.isAwaitingOnWindowDetected || window.lifeStatus != .alive { break }
                if window.windowId != currentlyManipulatedWithMouseWindowId {
                    window.savedFloatingFrame = nil
                    window.needsFloatingFrameRestore = false
                    lastAppliedLayoutVirtualRect = virtual
                    if let focusFrame = FocusMode.shared.frame(for: window, in: context.workspace) {
                        // Record the frame actually applied, not the tile rect, so the tiled frame is
                        // written again when Focus Mode ends (the redundant-write skip below compares rects)
                        lastAppliedLayoutPhysicalRect = focusFrame
                        window.setAxFrame(focusFrame.topLeftCorner, focusFrame.size)
                    } else if window.isFullscreen && window == context.workspace.rootTilingContainer.mostRecentNonEmptyWindowRecursive {
                        lastAppliedLayoutPhysicalRect = nil
                        window.layoutFullscreen(context)
                    } else {
                        window.isFullscreen = false
                        window.applyTiledFrame(physicalRect)
                    }
                }
            case .tilingContainer(let container):
                lastAppliedLayoutPhysicalRect = physicalRect
                lastAppliedLayoutVirtualRect = virtual
                switch container.layout {
                    case .tiles:
                        try await container.layoutTiles(point, width: width, height: height, virtual: virtual, context)
                    case .accordion:
                        try await container.layoutAccordion(point, width: width, height: height, virtual: virtual, context)
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
                return // Nothing to do for weirdos
        }
    }
}

private struct LayoutContext {
    let workspace: Workspace
    let resolvedGaps: ResolvedGaps
    let adaptiveLayoutEnabled: Bool

    @MainActor
    init(_ workspace: Workspace, adaptiveLayoutEnabled: Bool) {
        self.workspace = workspace
        self.resolvedGaps = ResolvedGaps(gaps: config.gaps, monitor: workspace.workspaceMonitorInfo)
        self.adaptiveLayoutEnabled = adaptiveLayoutEnabled
    }
}

extension Window {
    @MainActor
    fileprivate func layoutFloatingWindow(_ context: LayoutContext, _ windowRect: Rect?) {
        if isHiddenInCorner { return }
        if let focusFrame = FocusMode.shared.frame(for: self, in: context.workspace) {
            setAxFrame(focusFrame.topLeftCorner, focusFrame.size)
            return
        }
        let workspace = context.workspace
        // Wait until the workspace is visible. A hidden window's AX frame describes its parking
        // corner, and a later unhide would overwrite any position restored there.
        let canRemember = workspace.isVisible && !isFullscreen
        if canRemember && needsFloatingFrameRestore {
            needsFloatingFrameRestore = false
            let bounds = workspace.workspaceMonitorInfo.visibleRect
            if let frame = savedFloatingFrame?.restored(in: bounds) {
                lastFloatingSize = frame.size
                savedFloatingFrame = SavedFloatingFrame(frame, in: bounds)
                if frame != windowRect { setAxFrame(frame.topLeftCorner, frame.size) }
                return
            }
        }
        let currentMonitor = windowRect?.center.monitorApproximation
        if let currentMonitor, let windowRect, workspace != currentMonitor.visibleWorkspace {
            let windowTopLeftCorner = windowRect.topLeftCorner
            let xProportion = (windowTopLeftCorner.x - currentMonitor.visibleRect.topLeftX) / currentMonitor.visibleRect.width
            let yProportion = (windowTopLeftCorner.y - currentMonitor.visibleRect.topLeftY) / currentMonitor.visibleRect.height

            let workspaceRect = workspace.workspaceMonitorInfo.visibleRect
            var newX = workspaceRect.topLeftX + xProportion * workspaceRect.width
            var newY = workspaceRect.topLeftY + yProportion * workspaceRect.height

            let windowWidth = windowRect.width
            let windowHeight = windowRect.height
            newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
            newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

            setAxFrame(Point(x: newX, y: newY), nil)
        } else if canRemember, let windowRect, windowRect.width > 0, windowRect.height > 0 {
            // Reuse the normal layout read. No additional Accessibility calls on the save path.
            savedFloatingFrame = SavedFloatingFrame(windowRect, in: workspace.workspaceMonitorInfo.visibleRect)
        }
        if isFullscreen {
            layoutFullscreen(context)
            isFullscreen = false
        }
    }

    @MainActor
    fileprivate func layoutFullscreen(_ context: LayoutContext) {
        let monitorRect = noOuterGapsInFullscreen
            ? context.workspace.workspaceMonitorInfo.visibleRect
            : context.workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
        setAxFrame(monitorRect.topLeftCorner, CGSize(width: monitorRect.width, height: monitorRect.height))
    }
}

extension TilingContainer {
    /// Children that take part in the layout. Windows still awaiting their `on-window-detected`
    /// callbacks are left out: reserving space for a window that is about to be moved elsewhere
    /// makes its siblings jump, and the space is handed back a moment later.
    @MainActor
    private func layoutChildren(adaptiveLayoutEnabled: Bool) -> [TreeNode] {
        adaptiveLayoutEnabled ? adaptiveParticipatingChildren(self) : tiledParticipatingChildren(self)
    }

    @MainActor
    fileprivate func layoutTiles(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        var point = point
        var virtualPoint = virtual.topLeftCorner
        let children = layoutChildren(adaptiveLayoutEnabled: context.adaptiveLayoutEnabled)
        let configuredGap = context.resolvedGaps.inner.get(orientation).toDouble()
        var rawGap = orientation == .h
            ? adaptiveEffectiveHorizontalGap(configuredGap: configuredGap, width: width, childCount: children.count)
            : configuredGap

        let (displayedWeights, effectiveGap) = tileAllocation(
            children: children,
            width: width,
            height: height,
            rawGap: rawGap,
            configuredGap: configuredGap,
            context: context,
        )
        rawGap = effectiveGap
        let lastIndex = children.indices.last
        for (i, child) in children.enumerated() {
            let displayedWeight = displayedWeights[i]
            // Gaps. Consider 4 cases:
            // 1. Multiple children. Layout first child
            // 2. Multiple children. Layout last child
            // 3. Multiple children. Layout child in the middle
            // 4. Single child   let rawGap = gaps.inner.get(orientation).toDouble()
            let gap = rawGap - (i == 0 ? rawGap / 2 : 0) - (i == lastIndex ? rawGap / 2 : 0)
            let rawChildWidth = orientation == .h ? displayedWeight - gap : width
            let childWidth = context.adaptiveLayoutEnabled ? max(1, rawChildWidth) : rawChildWidth
            let childHeight = orientation == .v ? max(0.000_001, displayedWeight - gap) : height
            try await child.layoutRecursive(
                i == 0 ? point : point.addingOffset(orientation, rawGap / 2),
                width: childWidth,
                height: childHeight,
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: orientation == .h ? displayedWeight : width,
                    height: orientation == .v ? displayedWeight : height,
                ),
                context,
            )
            virtualPoint = orientation == .h ? virtualPoint.addingXOffset(displayedWeight) : virtualPoint.addingYOffset(displayedWeight)
            point = orientation == .h ? point.addingXOffset(displayedWeight) : point.addingYOffset(displayedWeight)
        }
    }

    /// This entire projection is synchronous: no temporary weight is exposed across a recursive layout await.
    @MainActor
    private func tileAllocation(
        children: [TreeNode],
        width: CGFloat,
        height: CGFloat,
        rawGap: CGFloat,
        configuredGap: CGFloat,
        context: LayoutContext,
    ) -> ([CGFloat], CGFloat) {
        var rawGap = rawGap
        let retainsInvisibleShares = children.count != self.children.count
        let retainedWeights = children.map { $0.getWeight(orientation) }
        let retainedCache = adaptiveLayoutProportionCache
        defer {
            if retainsInvisibleShares {
                for (child, weight) in zip(children, retainedWeights) { child.setLayoutWeight(orientation, weight) }
                adaptiveLayoutProportionCache = retainedCache
            }
        }
        if retainsInvisibleShares {
            let projected = projectedWeights(children: children, dimension: orientation == .h ? width : height)
            for (child, weight) in zip(children, projected) { child.setLayoutWeight(orientation, weight) }
        }
        preserveAdaptiveProportionsIfNeeded(
            children: children,
            dimension: orientation == .h ? width : height,
            innerGap: rawGap,
            adaptiveLayoutEnabled: context.adaptiveLayoutEnabled,
        )

        if context.adaptiveLayoutEnabled, orientation == .h {
            enforceAdaptiveHorizontalMinimums(
                children: children,
                width: width,
                horizontalGap: rawGap,
                minimumWindowWidth: adaptiveMinimumWindowPhysicalWidth(
                    availableWidth: context.workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps.width,
                    config: config.adaptiveLayout,
                ),
            )
        } else if orientation == .h {
            enforceObservedHorizontalMinimums(children: children, width: width, horizontalGap: rawGap)
        }
        if orientation == .v {
            rawGap = enforceVerticalMinimums(
                children: children,
                height: height,
                configuredGap: configuredGap,
                minimumWindowHeight: CGFloat(config.minimumWindowHeight),
            )
        }

        let weights = children.map { $0.getWeight(orientation) }
        let delta = ((orientation == .h ? width : height) - weights.reduce(0, +)).div(children.count) ?? 0
        let displayedWeights = weights.map { $0 + delta }
        if !retainsInvisibleShares {
            for (child, weight) in zip(children, displayedWeights) { child.setLayoutWeight(orientation, weight) }
        }
        return (displayedWeights, rawGap)
    }

    @MainActor
    fileprivate func layoutAccordion(_ point: Point, width: CGFloat, height: CGFloat, virtual: Rect, _ context: LayoutContext) async throws {
        guard let mostRecentChild = mostRecentInhabitedChild else { return }
        let children = layoutChildren(adaptiveLayoutEnabled: context.adaptiveLayoutEnabled)
        adaptiveLayoutProportionCache = AdaptiveLayoutProportionCache(
            orientation: orientation,
            layout: layout,
            participatingChildren: children.map(ObjectIdentifier.init),
            dimension: orientation == .h ? width : height,
            adaptiveLayoutEnabled: context.adaptiveLayoutEnabled,
        )
        let mruIndex: Int = children.firstIndex { $0 === mostRecentChild } ?? 0
        for (index, child) in children.enumerated() {
            let padding = CGFloat(config.accordionPadding)
            var (lPadding, rPadding): (CGFloat, CGFloat) = switch index {
                case 0 where children.count == 1: (0, 0)
                case 0:                           (0, padding)
                case children.indices.last:       (padding, 0)
                case mruIndex - 1:                (0, 2 * padding)
                case mruIndex + 1:                (2 * padding, 0)
                default:                          (padding, padding)
            }
            if orientation == .v {
                let configuredGap = CGFloat(context.resolvedGaps.inner.vertical)
                (lPadding, rPadding) = effectiveAccordionVerticalPadding(
                    self,
                    children: children,
                    index: index,
                    height: height,
                    verticalGap: configuredGap,
                )
            }
            switch orientation {
                case .h:
                    try await child.layoutRecursive(
                        point + Point(x: lPadding, y: 0),
                        width: width - rPadding - lPadding,
                        height: height,
                        virtual: virtual,
                        context,
                    )
                case .v:
                    try await child.layoutRecursive(
                        point + Point(x: 0, y: lPadding),
                        width: width,
                        height: max(0.000_001, height - lPadding - rPadding),
                        virtual: virtual,
                        context,
                    )
            }
        }
    }

    @MainActor
    private func preserveAdaptiveProportionsIfNeeded(
        children: [TreeNode],
        dimension: CGFloat,
        innerGap: CGFloat,
        adaptiveLayoutEnabled: Bool,
    ) {
        let nextCache = AdaptiveLayoutProportionCache(
            orientation: orientation,
            layout: layout,
            participatingChildren: children.map(ObjectIdentifier.init),
            dimension: dimension,
            adaptiveLayoutEnabled: adaptiveLayoutEnabled,
        )
        let previousCache = adaptiveLayoutProportionCache
        adaptiveLayoutProportionCache = nextCache

        let currentWeights = children.map { $0.getWeight(orientation) }
        let totalWeight = currentWeights.reduce(0, +)
        guard totalWeight > 0, currentWeights.allSatisfy({ $0 > 0 }) else { return }
        let wasOrIsAdaptive = adaptiveLayoutEnabled || previousCache?.adaptiveLayoutEnabled == true
        let topologyIsUnchanged = previousCache?.orientation == nextCache.orientation &&
            previousCache?.layout == nextCache.layout &&
            previousCache?.participatingChildren == nextCache.participatingChildren
        let additiveDelta = (dimension - totalWeight).div(children.count)
        let additiveWouldCollapseAChild = additiveDelta.map { delta in
            currentWeights.enumerated().contains { index, weight in
                let requiredGap = innerGap -
                    (index == children.indices.first ? innerGap / 2 : 0) -
                    (index == children.indices.last ? innerGap / 2 : 0)
                return weight + delta <= requiredGap
            }
        } ?? false
        guard wasOrIsAdaptive,
              (topologyIsUnchanged && previousCache?.dimension != dimension || additiveWouldCollapseAChild)
        else { return }

        let scale = dimension / totalWeight
        let proportionalWeights = currentWeights.map { $0 * scale }
        let requiredGaps = children.indices.map { index in
            innerGap -
                (index == children.indices.first ? innerGap / 2 : 0) -
                (index == children.indices.last ? innerGap / 2 : 0)
        }
        let proportionalWouldCollapseAChild = zip(proportionalWeights, requiredGaps)
            .contains { weight, requiredGap in weight <= requiredGap }
        if proportionalWouldCollapseAChild {
            let contentWeights = zip(currentWeights, requiredGaps).map { weight, requiredGap in
                weight - requiredGap
            }
            let availableContent = dimension - requiredGaps.reduce(0, +)
            let totalContentWeight = contentWeights.reduce(0, +)
            if availableContent > 0,
               totalContentWeight > 0,
               contentWeights.allSatisfy({ $0 > 0 })
            {
                let contentScale = availableContent / totalContentWeight
                for index in children.indices {
                    children[index].setLayoutWeight(
                        orientation,
                        requiredGaps[index] + contentWeights[index] * contentScale,
                    )
                }
                return
            }
        }
        for (child, weight) in zip(children, proportionalWeights) {
            child.setLayoutWeight(orientation, weight)
        }
    }
}
