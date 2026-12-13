import Common
import Foundation

/// Model inputs are captured and consumed on the main actor in one synchronous pass.
/// The recursive walk neither touches Accessibility nor installs temporary tile weights.
struct TilingPlan {
    let region: LayoutRegion
    let widthAdjustment: AdaptiveWidthAdjustment?
    private let draggedWindow: OpaqueWindowId?
    var containers: [ContainerLayout] = []
    private(set) var windows: [PlannedTile] = []

    @MainActor
    init(_ sizing: WorkspaceSizing, anchor: WorkspaceResizeAnchor?, excluding draggedWindow: OpaqueWindowId?) {
        let frame = sizing.workspaceFrame(anchor: anchor)
        region = LayoutRegion.workspace(frame.bounds)
        widthAdjustment = frame.adjustment
        self.draggedWindow = draggedWindow
    }

    /// A dragged tile keeps its space in the split. The native drag owns its frame.
    @MainActor
    mutating func append(_ window: Window, parent: TilingContainer, region: LayoutRegion, workspace: Workspace) {
        guard window.windowId != draggedWindow else { return }
        let fullscreen = window.isFullscreen && window === workspace.rootTilingContainer.mostRecentNonEmptyWindowRecursive
        windows.append(PlannedTile(
            window: window,
            parent: parent,
            generation: window.nativeGeometryGeneration,
            revision: window.frameWriteRevision,
            virtual: region.virtual,
            placement: TiledPlacement(
                tile: region.physical,
                focus: FocusMode.shared.frame(for: window, in: workspace),
                fullscreen: fullscreen ? window.fullscreenFrame(in: workspace) : nil,
            ),
        ))
    }
}

struct ContainerLayout {
    let container: TilingContainer
    let region: LayoutRegion
    let cache: AdaptiveLayoutProportionCache?
    let weights: [(TreeNode, CGFloat)]
}

struct PlannedTile {
    let window: Window
    let parent: TilingContainer
    let generation: Int
    let revision: Int
    let virtual: Rect
    let placement: TiledPlacement
}

extension Window {
    @MainActor
    func fullscreenFrame(in workspace: Workspace) -> Rect {
        noOuterGapsInFullscreen
            ? workspace.workspaceMonitorInfo.visibleRect
            : workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps
    }
}
