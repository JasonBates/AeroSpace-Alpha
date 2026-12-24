import Common

/// Per-app correspondence between tree nodes and macOS windows. Only value snapshots
/// cross to the AX worker. A newer focus can arrive while a read is in progress.
final class NativeWindowIdentity {
    struct BeforeRead: Sendable {
        let statuses: [UInt32: WindowLifeStatus]
        let pendingFocus: UInt32?
        let pruning: Set<UInt32>

        func retainingWindows<T>(_ windows: [UInt32: T]) -> [UInt32: T] {
            windowsAfterTabPruning(windows, pruning: pruning, pendingFocus: pendingFocus)
        }
    }

    struct Snapshot: Sendable {
        let statuses: [UInt32: WindowLifeStatus]
        let read: WindowListRead
        let fingerprints: [UInt32: AxNativeTabGroupFingerprint]
        let fingerprintPending: Set<UInt32>
        let mouseDownDuringRead: Bool
        /// The listed windows. nil when the list could not be read
        var enumerated: Set<UInt32>? = nil
    }

    private var mapping = BiDictionary<OpaqueWindowId, UInt32>()
    private var enumeration = WindowEnumerationState()
    private var pruning: Set<UInt32> = []

    func nativeId(of id: OpaqueWindowId) -> UInt32? { mapping.forward[id] }
    func logicalId(of id: UInt32) -> OpaqueWindowId? { mapping.backward[id] }

    @MainActor var beforeRead: BeforeRead {
        BeforeRead(statuses: enumeration.lastStatuses, pendingFocus: enumeration.pendingFocus, pruning: pruning)
    }

    @MainActor func recordFocus(_ id: UInt32?) {
        guard let id, logicalId(of: id).flatMap({ Window.get(byId: $0) }) == nil else {
            enumeration.pendingFocus = nil
            return
        }
        enumeration.pendingFocus = id
    }

    @MainActor private func getOrRegister(_ id: UInt32) -> OpaqueWindowId {
        if let existing = logicalId(of: id) { return existing }
        let logical = OpaqueWindowId.nextUniqId()
        mapping.put(logical, id)
        return logical
    }

    /// Apply the swap before publishing a new logical ID. A known destination can be
    /// a different window focused after Cmd-W and must never absorb the source.
    ///
    /// recentClick: the left button was pressed or released moments ago. A known destination shown in place of a
    /// hidden tab right after a click is a tab merged in from another window (Window > Merge All Windows, a tab
    /// dragged into the group) being clicked: it keeps its logical window, but takes the hidden tab's tree slot,
    /// so the group, one window on screen, does not move. Without a click (Cmd-W) both windows stay where they are.
    @MainActor func reconcile(
        _ snapshot: Snapshot, after prior: BeforeRead,
        nativeTabs: Bool, mouseDown: Bool, locked: Bool, recentClick: Bool = false,
        pendingWrites: some Sequence<OpaqueWindowId>,
        cancelFrameWrite: (OpaqueWindowId) -> Void,
    ) -> MacAppRefreshResult {
        pruning = []
        var statuses = snapshot.statuses
        let deferTabs = snapshot.mouseDownDuringRead || mouseDown
        if nativeTabs, deferTabs, !locked, snapshot.read == .complete {
            // A click may hide a tab before its replacement can be registered (Alpha #4).
            // Hold visibility until mouse-up, without resurrecting windows that actually closed.
            for id in statuses.keys {
                statuses[id] = prior.statuses[id] ?? .invisible
            }
        }
        var shownKnownTab: (shown: Window, hidden: Window)?
        let candidate = enumeration.record(
            &statuses,
            pendingAtStart: prior.pendingFocus,
            incomplete: snapshot.read != .complete,
            fingerprintPending: snapshot.fingerprintPending,
            nativeTabs: nativeTabs,
            mouseDown: deferTabs,
        ) { [mapping] background, frontmost in
            guard !locked, nativeTabFingerprintsMatch(snapshot.fingerprints[background], snapshot.fingerprints[frontmost]) else { return false }
            let source = mapping.backward[background].flatMap { Window.get(byId: $0) }
            let destination = mapping.backward[frontmost].flatMap { Window.get(byId: $0) }
            if let source, let destination { shownKnownTab = (destination, source) }
            return canRemapNativeTabWindow(source: source, destination: destination)
        }
        if candidate == nil, enumeration.pendingFocus == nil, recentClick, let shownKnownTab,
           canConcludeNativeTabSwap(incomplete: snapshot.read != .complete, hasFingerprintPendingWindows: !snapshot.fingerprintPending.isEmpty)
        {
            swapIntoShownTabSlot(shown: shownKnownTab.shown, hidden: shownKnownTab.hidden)
        }
        if let candidate {
            let logical = getOrRegister(candidate.background)
            let window = Window.get(byId: logical)
            cancelFrameWrite(logical)
            if remapNativeTabWindow(background: candidate.background, frontmost: candidate.frontmost, mapping: &mapping, window: window) != nil {
                statuses[candidate.background] = nil
                pruning.insert(candidate.background)
            }
        }
        var result: [OpaqueWindowId: WindowLifeStatus] = [:]
        for (id, lifeStatus) in statuses {
            result[getOrRegister(id)] = lifeStatus
        }
        for id in pendingWrites where result[id] == nil { cancelFrameWrite(id) }
        if snapshot.read == .complete && snapshot.fingerprintPending.isEmpty {
            mapping.removeAll { logical, _ in
                result[logical] == nil && Window.get(byId: logical) == nil && !isClosedWindowCached(logical)
            }
        }
        return enumeration.result(windows: result, read: snapshot.read)
    }
}

func nativeTabFingerprintsMatch(_ background: AxNativeTabGroupFingerprint?, _ frontmost: AxNativeTabGroupFingerprint?) -> Bool {
    guard let background, let frontmost else { return false }
    return background == frontmost
}
