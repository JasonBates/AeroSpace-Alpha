import AppKit
import Common

@MainActor var currentlyManipulatedWithMouseWindowId: OpaqueWindowId? = nil
var isLeftMouseButtonDown: Bool { NSEvent.pressedMouseButtons == 1 }

/// A click in another application must not authorize a tab slot swap.
@MainActor var tabPress: TabPress?

struct TabPress {
    /// The active app. Its menu items, such as Merge All Windows, aren't in one of its windows
    let pid: pid_t?
    /// The app whose window was pressed. A press on an inactive app's tab also switches it
    var clicked: pid_t? = nil
    let start: Point
    let id = ContinuousClock.now
    private(set) var end: Point?
    private(set) var released: ContinuousClock.Instant?

    mutating func release(pid: pid_t?, at point: Point, now: ContinuousClock.Instant = .now) {
        guard belongs(to: pid) else { return }
        released = now
        end = point
    }

    func isRecent(in pid: pid_t, now: ContinuousClock.Instant = .now) -> Bool {
        guard belongs(to: pid), let released else { return false }
        return now < released.advanced(by: .seconds(2))
    }

    private func belongs(to pid: pid_t?) -> Bool { self.pid == pid || (clicked != nil && clicked == pid) }

    /// The display a drag ended on
    @MainActor var dropDisplay: Rect? {
        guard let end else { return nil }
        let displays = globalUnsortedMonitorInfos
        guard let from = displays.first(where: { $0.rect.contains(start) }),
              let to = displays.first(where: { $0.rect.contains(end) }) else { return nil }
        // A tab merged from another display can be torn off without leaving the group's display. A click that
        // barely moved isn't a drag, and must not place a window that opens after it.
        let dragged = abs(end.x - start.x) > 40 || abs(end.y - start.y) > 40
        return dragged || from.rect != to.rect ? to.rect : nil
    }
}

/// An AX event can outlive the gesture, its native tab, or the workspace it belonged to.
@MainActor
struct MouseDragTarget {
    private static var gestureNumber = 0
    static func beginGesture() { gestureNumber += 1 }

    private let gesture = Self.gestureNumber
    private let generation: Int
    private let revision: Int
    private let parent: NonLeafTreeNodeObject?
    private let workspace: Workspace?

    init(_ window: Window) {
        generation = window.nativeGeometryGeneration
        revision = window.frameWriteRevision
        parent = window.parent
        workspace = window.nodeWorkspace
    }

    func isCurrent(_ window: Window) -> Bool {
        gesture == Self.gestureNumber && generation == window.nativeGeometryGeneration && revision == window.frameWriteRevision &&
            window.lifeStatus == .alive && window.parent === parent && window.nodeWorkspace === workspace &&
            !window.isHiddenInCorner &&
            (currentlyManipulatedWithMouseWindowId == nil || currentlyManipulatedWithMouseWindowId == window.windowId)
    }

    func canApply(_ window: Window, buttonDown: Bool) -> Bool {
        guard isCurrent(window) else { return false }
        if buttonDown { return true }
        // Mouse-up can precede the first geometry reply. In that case release cleanup had no
        // tracked window to invalidate. Let the enclosing light session put the tile back.
        if parent is TilingContainer {
            window.lastAppliedLayoutPhysicalRect = nil
        }
        return false
    }
}

@MainActor
func mouseDragTarget(_ window: Window) async throws -> MouseDragTarget? {
    guard isLeftMouseButtonDown else { return nil }
    let target = MouseDragTarget(window)
    guard target.isCurrent(window), try await getNativeFocusedWindow(.cancellable) == .res(window),
          target.isCurrent(window) else { return nil }
    return target
}

/// Same motivation as in monitorFrameNormalized
var mouseLocation: Point { NSEvent.mouseLocation.asMyPoint.withYAxisFlipped }
