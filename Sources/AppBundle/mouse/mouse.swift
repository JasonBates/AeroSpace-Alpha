import AppKit
import Common

@MainActor var currentlyManipulatedWithMouseWindowId: OpaqueWindowId? = nil
var isLeftMouseButtonDown: Bool { NSEvent.pressedMouseButtons == 1 }

/// A click in another application must not authorize a tab slot swap.
@MainActor var lastLeftMouseEvent: (pid: pid_t?, time: ContinuousClock.Instant)?
@MainActor func hadRecentLeftClick(in pid: pid_t, now: ContinuousClock.Instant = .now) -> Bool {
    guard let lastLeftMouseEvent, lastLeftMouseEvent.pid == pid else { return false }
    return now < lastLeftMouseEvent.time.advanced(by: .seconds(2))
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
