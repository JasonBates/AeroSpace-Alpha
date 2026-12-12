import Common

/// A startup can see scattered windows before restoration, then receive further windows
/// as other apps respond. The same value owns detection, deferred placement and the
/// decision to save. No live window, display or file handle crosses this boundary.
struct LayoutRecovery {
    enum Detection: Equatable {
        case newWindow
        case awaitingRestore
        case late(PendingPlacement)
    }

    private enum Phase {
        case detecting(PersistedLayout?)
        case applying
        case ready
    }

    private var phase: Phase
    private var unresolved: UnresolvedPlacements
    private var awaitingAnnouncement: Set<OpaqueWindowId> = []
    private var lastSaved: PersistedLayout?

    init(_ layout: PersistedLayout? = nil) {
        phase = .detecting(layout)
        unresolved = UnresolvedPlacements(layout)
    }

    mutating func detect(
        _ windowId: OpaqueWindowId,
        identity: @autoclosure () -> PersistedWindowIdentity?,
        canPlaceLate: Bool,
    ) -> Detection {
        guard !unresolved.isEmpty, let id = identity(), let placement = unresolved.take(id) else { return .newWindow }
        if case .detecting(.some) = phase {
            awaitingAnnouncement.insert(windowId)
            return .awaitingRestore
        }
        return canPlaceLate ? .late(placement) : .newWindow
    }

    /// Do not keep a mutable reference to this state while applying the tree asynchronously.
    mutating func beginRestore() -> PersistedLayout? {
        guard case let .detecting(layout) = phase else { return nil }
        phase = .applying
        return layout
    }

    /// Listeners should learn of a restored window only once its final workspace is known.
    mutating func finishRestore(_ restored: Set<PersistedWindowIdentity>) -> Set<OpaqueWindowId> {
        for id in restored { unresolved.take(id) }
        phase = .ready
        defer { awaitingAnnouncement = [] }
        return awaitingAnnouncement
    }

    /// A failed atomic write must not suppress the next attempt to save the same tree.
    mutating func saveIfChanged(
        _ capture: @autoclosure () -> PersistedLayout,
        write: (PersistedLayout) throws -> Void,
    ) rethrows {
        guard case .ready = phase else { return }
        var layout = capture()
        guard layout.windowCount > 0 else { return }
        unresolved.carryForward(into: &layout)
        guard layout != lastSaved else { return }
        try write(layout)
        lastSaved = layout
    }
}

private struct UnresolvedPlacements {
    private var fromTree: [PersistedWindowIdentity: PendingPlacement]
    private var deferred: [PersistedWindowIdentity: PendingPlacement]

    init(_ layout: PersistedLayout?) {
        fromTree = layout.map(pendingPlacements(of:)) ?? [:]
        deferred = layout?.deferred ?? [:]
    }

    var isEmpty: Bool { fromTree.isEmpty && deferred.isEmpty }

    @discardableResult
    mutating func take(_ id: PersistedWindowIdentity) -> PendingPlacement? {
        let previous = deferred.removeValue(forKey: id)
        return fromTree.removeValue(forKey: id) ?? previous
    }

    mutating func carryForward(into layout: inout PersistedLayout) {
        // Only carry placements from an actual tree, never those already given an extra restart.
        if fromTree.isEmpty { return }
        let detected = Set(layout.monitors.flatMap(\.workspaces).flatMap(\.allWindowIds).map(\.nativeWindowId))
        // An ID now owned by another process is no longer missing.
        fromTree = fromTree.filter { !detected.contains($0.key.nativeWindowId) }
        if !fromTree.isEmpty { layout.deferred = fromTree }
    }
}

func pendingPlacements(of layout: PersistedLayout) -> [PersistedWindowIdentity: PendingPlacement] {
    var result: [PersistedWindowIdentity: PendingPlacement] = [:]
    for workspace in layout.monitors.flatMap(\.workspaces) {
        func record(_ id: PersistedWindowIdentity, floating: Bool, adjustment: Double?, frame: SavedFloatingFrame? = nil) {
            result[id] = PendingPlacement(
                workspace: workspace.name,
                isFloating: floating,
                singleWindowWidthAdjustment: adjustment ?? 0,
                floatingFrame: floating ? frame : nil,
            )
        }
        for window in workspace.root.allWindows { record(window.id, floating: false, adjustment: window.singleWindowWidthAdjustment) }
        for window in workspace.floating {
            record(window.id, floating: true, adjustment: window.singleWindowWidthAdjustment, frame: window.floatingFrame)
        }
        for window in workspace.parked {
            record(window.id, floating: window.wasFloating, adjustment: window.singleWindowWidthAdjustment, frame: window.floatingFrame)
        }
    }
    return result
}
