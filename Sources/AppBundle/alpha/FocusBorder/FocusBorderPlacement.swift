import Common
import Foundation

/// Newly tiled windows must reach their target before the border appears. A drag instead
/// follows the live frame. A fullscreen window need not have a previous tile at all.
enum FocusBorderPlacement {
    case follow
    case tile(Rect)

    @MainActor
    init?(window: Window, draggedId: OpaqueWindowId?) {
        guard !window.isAwaitingOnWindowDetected else { return nil }
        switch window.windowParentCases {
            case .floatingWindowsContainer: self = .follow
            case .tilingContainer:
                if window.windowId == draggedId {
                    self = .follow
                } else if let target = window.lastAppliedLayoutPhysicalRect {
                    self = .tile(target)
                } else if window.isFullscreen {
                    self = .follow
                } else {
                    return nil
                }
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
                 .macosHiddenAppsWindowsContainer, .macosPopupWindowsContainer, nil: return nil
        }
    }

    func accepts(_ rect: Rect) -> Bool {
        guard rect.topLeftX.isFinite, rect.topLeftY.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0 else { return false }
        switch self {
            case .follow: return true
            case .tile(let target):
                let tolerance: CGFloat = 8
                return abs(rect.topLeftX - target.topLeftX) <= tolerance && abs(rect.topLeftY - target.topLeftY) <= tolerance
        }
    }
}

struct FocusedWindowBorderStyle: Equatable {
    let colorHex: String
    let width: Int
    let opacityPercent: Int
    let cornerRadius: Int
    let inset: Int

    // With zero inset the entire stroke sits outside the window. Keep the outer edge
    // concentric with the window's rounded corners even when the stroke overlaps it.
    private var expansion: CGFloat { CGFloat(width - min(max(inset, 0), width)) }
    var opacityFactor: CGFloat { CGFloat(min(max(opacityPercent, 0), 100)) / 100 }
    var outerRadius: CGFloat { CGFloat(cornerRadius) + expansion }

    /// Snap the panel edges to physical pixels. The underlying window never moves.
    func panelFrame(around frame: CGRect, scale: CGFloat = 1) -> CGRect {
        let rect = frame.insetBy(dx: -expansion, dy: -expansion)
        let s = scale.isFinite && scale > 0 ? scale : 1
        func snap(_ x: CGFloat) -> CGFloat { (x * s).rounded() / s }
        let x = snap(rect.minX)
        let y = snap(rect.minY)
        return CGRect(x: x, y: y, width: max(1 / s, snap(rect.maxX) - x), height: max(1 / s, snap(rect.maxY) - y))
    }
}
