import Common
import Foundation

struct ResizeRequest {
    let dimension: ResizeCmdArgs.Dimension
    let amount: ResizeAmount
    let independent: Bool

    enum Result {
        case resized, floating, noTarget, rejected
    }

    @MainActor
    func apply(to window: Window) -> Result {
        guard let workspace = window.nodeWorkspace else { return .noTarget }
        let focusFrame = FocusMode.shared.frame(for: window, in: workspace)
        if dimension == .height, let frame = focusFrame {
            let geometry = FocusMode.shared.baseGeometry(for: workspace)
            let requested = amount.requestedSize(frame.height)
            window.focusModeHeightAdjustment = geometry.clampedHeight(requested) - geometry.frame.height
            return .resized
        }

        let sizing = WorkspaceSizing(workspace)
        if dimension == .smart || dimension == .width {
            let focus = focusFrame == nil ? nil : FocusMode.shared.baseGeometry(for: workspace)
            if let base = focus?.frame.width ?? sizing.baseWidth(for: window) {
                let available = focus?.monitor.visibleRectPaddedByOuterGaps.width ?? sizing.available.width
                let current = window.singleWindowWidth(base: base, available: available)
                let width = window.clampedSingleWindowWidth(amount.requestedSize(current), available: available)
                window.singleWindowWidthAdjustment = width - base
                return .resized
            }
        }
        if window.isFloating { return .floating }
        let axis: Orientation? = switch dimension {
            case .width: .h
            case .height: .v
            case .smart: nil
            case .smartOpposite: TileResizeTarget.nearest(to: window, axis: nil)?.parent.orientation.opposite
        }
        guard let target = TileResizeTarget.nearest(to: window, axis: axis) else { return .noTarget }
        if target.parent.orientation == .v {
            let row = RowResize(target, in: workspace)
            return row?.apply(amount, in: workspace) == nil ? .rejected : .resized
        }
        if focusFrame == nil, sizing.resizeColumn(target.node, in: target.parent, independent: independent, requested: amount.requestedSize) {
            return .resized
        }
        return ColumnSplit(target).apply(amount) ? .resized : .rejected
    }

    /// Smart commands resize the longer or shorter side proportionally about the centre.
    func floatingBounds(_ rect: Rect, within bounds: Rect) -> Rect {
        let minFloatingWindowSide: CGFloat = 100
        let isWidthLonger = rect.width >= rect.height
        let axisIsWidth: Bool = switch dimension {
            case .width: true
            case .height: false
            case .smart: isWidthLonger
            case .smartOpposite: !isWidthLonger
        }
        let keepAspectRatio = dimension == .smart || dimension == .smartOpposite
        let current = axisIsWidth ? rect.width : rect.height
        let requested = amount.requestedSize(current)
        let newValue = max(requested, minFloatingWindowSide)
        var size = rect.size
        if keepAspectRatio {
            let minimumScale = minFloatingWindowSide / min(rect.width, rect.height)
            let scale = max(minimumScale, newValue / current)
            size = CGSize(width: rect.width * scale, height: rect.height * scale)
        } else if axisIsWidth {
            size.width = newValue
        } else {
            size.height = newValue
        }
        if keepAspectRatio && (size.width > bounds.width || size.height > bounds.height) {
            let fit = min(bounds.width / size.width, bounds.height / size.height)
            size = CGSize(width: size.width * fit, height: size.height * fit)
        }
        return floatingFrame(center: rect.center, size: size, within: bounds)
    }
}
