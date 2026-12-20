import Common
import CoreGraphics

struct MacAppRefreshResult: Sendable {
    let windows: [OpaqueWindowId: WindowLifeStatus]
    /// An incomplete observation cannot prove a new window or tab swap.
    let incomplete: Bool
    let shouldRetry: Bool
    let timedOut: Bool
    let deferredTabSource: UInt32?

    @MainActor func reconcileFocus(for app: any AbstractApp) {
        let focus = globalFocus
        // Each app reconciles its own windows. Another app's refresh must not undo a pending swap.
        guard let focused = focus.windowOrNil, focused.app === app, focused.lifeStatus != .alive else { return }
        if focused.lifeStatus == .invisible, let deferredTabSource, focused.nativeWindowId == deferredTabSource { return }
        _ = setFocus(to: focus.workspace.toLiveFocus())
    }

    static let empty = MacAppRefreshResult(windows: [:], incomplete: false, shouldRetry: false, timedOut: false, deferredTabSource: nil)
}

/// Tracks the enumerated windows that aren't tracked yet. A window whose native tab fingerprint couldn't be read
/// in time is skipped and returned: only that window waits for the retry (upstream ee90359d), the app's other
/// windows are tracked, and the app's refresh stays complete
func registerEnumeratedWindows<Element>(
    _ enumerated: [(windowId: UInt32, ax: Element)],
    register: (UInt32, Element) throws -> ResOrTimeout<Void>,
) rethrows -> Set<UInt32> {
    var fingerprintPending: Set<UInt32> = []
    for (id, ax) in enumerated {
        if case .timeout = try register(id, ax) { fingerprintPending.insert(id) }
    }
    return fingerprintPending
}

/// The previous background tab can regain focus before the next AXWindows list catches up.
/// Keep its AX element for the normal liveness check instead of mistaking pruning for closure.
func windowsAfterTabPruning<T>(_ windows: [UInt32: T], pruning: Set<UInt32>, pendingFocus: UInt32?) -> [UInt32: T] {
    windows.filter { $0.key == pendingFocus || !pruning.contains($0.key) }
}

enum WindowListRead {
    case complete, unavailable, timedOut

    /// A failed list cannot prove that responding windows became invisible. A successful
    /// empty list can, as can a locked session where the worker deliberately skips AX checks.
    static func observe(
        tracked: some Collection<UInt32>,
        enumerated: Set<UInt32>?,
        previous: [UInt32: WindowLifeStatus],
        unresponsive: Bool,
        locked: Bool,
    ) -> (statuses: [UInt32: WindowLifeStatus], read: WindowListRead) {
        let read: WindowListRead = if unresponsive {
            .timedOut
        } else if enumerated == nil && !locked && !tracked.isEmpty {
            .unavailable
        } else {
            .complete
        }
        let statuses = tracked.associate { id in
            retainedWindowLifeStatus(previously: previous[id], isEnumerated: enumerated?.contains(id) == true, incomplete: read != .complete)
        }
        return (statuses, read)
    }
}

struct WindowEnumerationState {
    // Visibility survives AX timeouts even if native tab matching is off or temporarily deferred.
    private(set) var lastStatuses: [UInt32: WindowLifeStatus] = [:]
    private var tabBaseline: [UInt32: WindowLifeStatus] = [:]
    var pendingFocus: UInt32? {
        didSet {
            if pendingFocus != oldValue { deferredTabSource = nil }
        }
    }
    private var retriedUnavailableList = false
    private var deferredTabSource: UInt32?

    mutating func result(windows: [OpaqueWindowId: WindowLifeStatus], read: WindowListRead) -> MacAppRefreshResult {
        // Some apps never support AXWindows. Retry a lost list once after a known snapshot,
        // then wait for another event. Actual timeouts retain their normal retry backoff.
        let shouldRetry: Bool
        switch read {
            case .complete:
                retriedUnavailableList = false
                shouldRetry = pendingFocus != nil
            case .unavailable:
                shouldRetry = !retriedUnavailableList && !lastStatuses.isEmpty
                retriedUnavailableList = true
            case .timedOut: shouldRetry = true
        }
        return MacAppRefreshResult(
            windows: windows, incomplete: read != .complete || pendingFocus != nil,
            shouldRetry: shouldRetry, timedOut: read == .timedOut, deferredTabSource: deferredTabSource,
        )
    }

    mutating func record(
        _ statuses: inout [UInt32: WindowLifeStatus],
        pendingAtStart: UInt32?,
        incomplete: Bool,
        fingerprintPending: Set<UInt32>,
        nativeTabs: Bool,
        mouseDown: Bool,
        canRemap: (UInt32, UInt32) -> Bool,
    ) -> (background: UInt32, frontmost: UInt32)? {
        guard !incomplete else { return nil }
        lastStatuses = statuses
        deferredTabSource = nil
        // Focus has already registered the AX element. If AXWindows lags, it's still tracked
        // as invisible. A missing entry means it closed, unless registration itself timed out.
        // Never clear a newer focus that arrived while awaiting the AX worker.
        if let id = pendingFocus, id == pendingAtStart, statuses[id] != .invisible, !fingerprintPending.contains(id) {
            pendingFocus = nil
        }
        guard nativeTabs, !mouseDown else { return nil }
        if let pendingFocus {
            // AXFocusedWindow can get ahead of AXWindows by a refresh. Only defer focus fallback
            // if making that single tab visible would produce a unique, compatible replacement.
            // Keep both native windows invisible to layout until the list actually catches up.
            if pendingFocus == pendingAtStart, statuses[pendingFocus] == .invisible {
                var predicted = statuses
                predicted[pendingFocus] = .alive
                if let pair = nativeTabRemapCandidate(previous: tabBaseline, current: predicted, isMouseButtonDown: false),
                   pair.frontmost == pendingFocus, canRemap(pair.background, pair.frontmost)
                {
                    deferredTabSource = pair.background
                }
            }
            return nil
        }
        let candidate = nativeTabRemapCandidate(previous: tabBaseline, current: statuses, isMouseButtonDown: mouseDown)
        let complete = canConcludeNativeTabSwap(incomplete: incomplete, hasFingerprintPendingWindows: !fingerprintPending.isEmpty)
        if complete { tabBaseline = statuses }
        guard let candidate, canRemap(candidate.background, candidate.frontmost) else { return nil }
        guard complete else {
            // A later retry may still remap this ID. Registering it independently now would
            // permanently make it a known destination. Leave unrelated windows available.
            deferredTabSource = candidate.background
            statuses[candidate.frontmost] = nil
            return nil
        }
        return candidate
    }
}

/// A native tab swap is concluded by comparing a refresh with the last one it was allowed to look at. A refresh
/// that left out windows (an incomplete window list, or a window whose fingerprint timed out, which may be the new
/// tab) can't prove a swap, and moving the comparison past it would miss the swap for good
func canConcludeNativeTabSwap(incomplete: Bool, hasFingerprintPendingWindows: Bool) -> Bool {
    !incomplete && !hasFingerprintPendingWindows
}

/// A tab swap replaces one still-existing, now-invisible native window with one newly visible
/// native window. A genuine destroyed window is absent and must follow closure handling instead.
func nativeTabRemapCandidate(
    previous: [UInt32: WindowLifeStatus],
    current: [UInt32: WindowLifeStatus],
    isMouseButtonDown: Bool,
) -> (background: UInt32, frontmost: UInt32)? {
    guard !isMouseButtonDown else { return nil }
    let disappeared = previous.filter { $0.value == .alive && current[$0.key] != .alive }
    let appeared = current.filter { $0.value == .alive && previous[$0.key] != .alive }
    guard let old = disappeared.singleOrNil()?.key, current[old] == .invisible,
          let new = appeared.singleOrNil()?.key else { return nil }
    return (old, new)
}

@MainActor
func canRemapNativeTabWindow(source: Window?, destination: Window?) -> Bool {
    guard destination == nil else { return false }
    guard let source else { return true }
    return source.isBound && (source.parent is TilingContainer || source.parent is FloatingWindowsContainer)
}

/// Gives a native tab that is shown in place of another the hidden tab's tree slot (and workspace). Both are
/// tabs of one group, which is one window on screen, so the group stays where it was
@MainActor
@discardableResult
func swapIntoShownTabSlot(shown: Window, hidden: Window) -> Bool {
    guard shown !== hidden, shown.app === hidden.app,
          canRemapNativeTabWindow(source: shown, destination: nil),
          canRemapNativeTabWindow(source: hidden, destination: nil),
          shown.isFloating == hidden.isFloating,
          shown.nodeWorkspace?.isVisible == true, hidden.nodeWorkspace?.isVisible == true,
          !shown.isHiddenInCorner, !hidden.isHiddenInCorner,
          !shown.isAwaitingOnWindowDetected, !hidden.isAwaitingOnWindowDetected,
          !shown.isFullscreen, !hidden.isFullscreen else { return false }
    swapWindows(mruDominant: shown, hidden)
    return true
}

func shouldRegisterFocusedWindow(lifeStatus: WindowLifeStatus?, incomplete: Bool) -> Bool {
    !incomplete && lifeStatus == .alive
}

/// Change only the macOS backing window; the logical node, its tree slot and user sizing survive.
@MainActor
@discardableResult
func remapNativeTabWindow(
    background: UInt32,
    frontmost: UInt32,
    mapping: inout BiDictionary<OpaqueWindowId, UInt32>,
    window: Window?,
) -> OpaqueWindowId? {
    guard let logicalId = mapping.backward[background],
          window == nil || window?.isBound == true && window?.windowId == logicalId else { return nil }
    mapping.put(logicalId, frontmost)
    window?.invalidateNativeWindowGeometry()
    return logicalId
}

/// Whether a left button press changed which of an app's windows are listed: a tab clicked, dragged out of its
/// window or into another one, or Window > Merge All Windows. macOS moves windows by itself then, possibly to
/// another monitor, and a merged window can stay listed while it is moved into the group. A tab being dragged
/// stops being listed until it is dropped.
struct WindowsChangedByPress {
    /// Listed by the last enumeration with the button up
    private var listedBeforePress: Set<UInt32> = []
    private var unlistedDuringPress: Set<UInt32> = []

    /// Tearing off a background tab can add just one ID. Require a same-app
    /// cross-display gesture and confirm the frame on that display before placement.
    func possibleBackgroundDrop(_ enumerated: Set<UInt32>) -> UInt32? {
        guard !listedBeforePress.isEmpty, listedBeforePress.isSubset(of: enumerated),
              unlistedDuringPress.isEmpty else { return nil }
        return enumerated.subtracting(listedBeforePress).singleOrNil()
    }

    mutating func forgetDrag() { unlistedDuringPress.removeAll() }

    /// Consider only a tab that went missing during a drag or a replacement
    /// that appeared while another disappeared. A lone open or close is ambiguous.
    mutating func observe(enumerated: Set<UInt32>, isMouseButtonDown: Bool, hadRecentClick: Bool) -> Set<UInt32> {
        if isMouseButtonDown {
            unlistedDuringPress.formUnion(listedBeforePress.subtracting(enumerated))
            return []
        }
        defer {
            listedBeforePress = enumerated
            unlistedDuringPress = []
        }
        let dragged = unlistedDuringPress.intersection(enumerated)
        guard !unlistedDuringPress.isEmpty || (hadRecentClick && !listedBeforePress.isSubset(of: enumerated)) else { return [] }
        return dragged.union(enumerated.subtracting(listedBeforePress))
    }
}

func retainedWindowLifeStatus(previously: WindowLifeStatus?, isEnumerated: Bool, incomplete: Bool) -> WindowLifeStatus {
    if isEnumerated { return .alive }
    return incomplete ? previously ?? .invisible : .invisible
}

/// Decides whether a tracked window is still alive during a refresh.
///
/// `_AXUIElementGetWindow` failing used to mean
/// "closed", but an app that hangs or is too busy to respond fails it with a timeout once the AX
/// messaging timeout expires, and its windows were garbage collected
/// (https://github.com/nikitabobko/AeroSpace/issues/1216, upstream PR #2317). On a timeout, ask
/// the WindowServer whether the window still exists instead, and once the app timed out, skip AX for the
/// rest of the refresh. The caller supplies a lazily captured, per-app WindowServer snapshot so off-screen
/// windows remain alive without making one WindowServer request per tracked window.
///
/// Only a definite answer closes a window: a failed AX read, or a WindowServer that lists the app's windows
/// without this one. When the WindowServer can't answer either (`windowStillExists` returns nil), the window
/// is kept, as upstream 2/n (ee3ef3f2) keeps every window whose AX read timed out.
func isTrackedWindowAlive(
    isAppUnresponsive: inout Bool,
    containingWindowId: () -> ResOrTimeout<CGWindowID?>,
    windowStillExists: () -> Bool?,
) -> Bool {
    if isAppUnresponsive { return windowStillExists() ?? true }
    switch containingWindowId() {
        case .res(_?): return true
        // the app hangs or is too busy to respond. Don't mistake it for a closed window
        case .timeout:
            isAppUnresponsive = true
            return windowStillExists() ?? true
        case .res(nil): return false
    }
}
