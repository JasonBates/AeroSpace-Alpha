import Common

/// The only layout pass that performs native reads and writes. Commit the tiled plan in one
/// actor turn. Floating frames need a separate observation because users can move them freely.
@MainActor
extension Workspace {
    func layoutWorkspace() async throws {
        try checkCancellation(.cancellable)
        guard let plan = planTiling(anchor: currentResizeAnchor(for: self), excluding: currentlyManipulatedWithMouseWindowId) else {
            adaptiveWidthAdjustment = nil
            return
        }
        adaptiveWidthAdjustment = plan.widthAdjustment
        lastAppliedLayoutPhysicalRect = plan.region.physical
        lastAppliedLayoutVirtualRect = plan.region.virtual
        for update in plan.containers {
            let container = update.container
            container.lastAppliedLayoutPhysicalRect = update.region.physical
            container.lastAppliedLayoutVirtualRect = update.region.virtual
            if let cache = update.cache { container.adaptiveLayoutProportionCache = cache }
            for (child, weight) in update.weights { child.setLayoutWeight(container.orientation, weight) }
        }
        for tile in plan.windows { tile.apply() }
        try await layoutFloatingWindows()
    }

    private func layoutFloatingWindows() async throws {
        let container = floatingWindowsContainer
        let windows = container.children.filterIsInstance(of: Window.self).filter { !$0.isAwaitingOnWindowDetected && $0.lifeStatus == .alive }
        guard !windows.isEmpty else { return }
        let bounds = workspaceMonitorInfo.visibleRect
        let visible = isVisible
        let observations = try await windows.mapConcurrentlyOnMain(.cancellable) { window in
            let generation = window.nativeGeometryGeneration
            let revision = window.frameWriteRevision
            return (generation, revision, try await window.getAxRect(.cancellable))
        }
        try checkCancellation(.cancellable)
        guard bounds == workspaceMonitorInfo.visibleRect, visible == isVisible else { return }
        for (window, (generation, revision, observed)) in zip(windows, observations) {
            guard window.frameWriteRevision == revision, window.nativeGeometryGeneration == generation,
                  window.parent === container, window.lifeStatus == .alive, !window.isAwaitingOnWindowDetected else { continue }
            window.lastAppliedLayoutPhysicalRect = nil
            window.lastAppliedLayoutVirtualRect = nil
            guard window.canApplyLayout, !window.isHiddenInCorner else { continue }

            let focus = FocusMode.shared.frame(for: window, in: self)
            let fullscreen = window.isFullscreen ? window.fullscreenFrame(in: self) : nil
            // Hidden AX frames describe parking corners. Only consume a saved frame on
            // a normal reveal, when neither a parking operation nor an override can undo it.
            let restore = window.needsFloatingFrameRestore && visible && fullscreen == nil && focus == nil
            let source = observed?.center.monitorApproximation
            let placement = FloatingPlacement(
                observed: observed,
                bounds: bounds,
                otherDisplay: source?.visibleWorkspace != self ? source?.visibleRect : nil,
                focus: focus,
                fullscreen: fullscreen,
                visible: visible,
                pending: restore ? window.savedFloatingFrame : nil,
            )
            if restore { window.needsFloatingFrameRestore = false }
            window.apply(placement, observed: observed, bounds: bounds)
        }
    }
}

@MainActor
extension PlannedTile {
    fileprivate func apply() {
        guard window.parent === parent, window.nativeGeometryGeneration == generation,
              window.frameWriteRevision == revision, window.canApplyLayout else { return }
        window.savedFloatingFrame = nil
        window.needsFloatingFrameRestore = false
        window.lastAppliedLayoutVirtualRect = virtual
        switch placement {
            case .focus(let frame):
                // Cache the override so leaving Focus Mode reapplies the tile.
                window.lastAppliedLayoutPhysicalRect = frame
                window.setAxFrame(frame.topLeftCorner, frame.size, reason: .focusMode)
            case .fullscreen(let frame):
                window.lastAppliedLayoutPhysicalRect = nil
                window.setAxFrame(frame.topLeftCorner, frame.size, reason: .fullscreen)
            case .tile(let frame):
                window.isFullscreen = false
                window.applyTiledFrame(frame)
        }
    }
}

@MainActor
extension Window {
    fileprivate var canApplyLayout: Bool {
        lifeStatus == .alive && !isAwaitingOnWindowDetected && windowId != currentlyManipulatedWithMouseWindowId
    }

    fileprivate func apply(_ placement: FloatingPlacement, observed: Rect?, bounds: Rect) {
        switch placement {
            case .unchanged: break
            case .focus(let frame):
                setAxFrame(frame.topLeftCorner, frame.size, reason: .focusMode)
            case .restore(let frame):
                lastFloatingSize = frame.size
                savedFloatingFrame = SavedFloatingFrame(frame, in: bounds)
                if frame != observed { setAxFrame(frame.topLeftCorner, frame.size, reason: .restore) }
            case .fullscreen(let frame):
                setAxFrame(frame.topLeftCorner, frame.size, reason: .fullscreen)
                isFullscreen = false
            case .move(let position):
                setAxFrame(position, nil, reason: .monitorMove)
            case .remember(let frame):
                savedFloatingFrame = SavedFloatingFrame(frame, in: bounds)
        }
    }
}
