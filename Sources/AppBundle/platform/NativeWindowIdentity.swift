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
    @MainActor func reconcile(
        _ snapshot: Snapshot, after prior: BeforeRead,
        nativeTabs: Bool, mouseDown: Bool, locked: Bool,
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
            return canRemapNativeTabWindow(source: source, destination: destination)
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
