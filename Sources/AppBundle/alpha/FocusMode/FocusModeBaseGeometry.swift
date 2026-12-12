import Common
import Foundation

/// Focus sizing is independent of the current tree, window reads and backdrop presentation.
struct FocusModeBaseGeometry {
    let monitor: MonitorInfo
    let available: Rect
    let frame: Rect

    /// Use the source when pinned, the main display for a pair, otherwise the middle display.
    static func destination(for source: MonitorInfo, among available: [MonitorInfo], stayOnMonitor: Bool) -> MonitorInfo {
        guard !stayOnMonitor, available.count > 1 else { return source }
        if available.count == 2 {
            return available.first(where: \.isMain) ?? source
        }
        let ordered = available.sortedBy([\.rect.minX, \.rect.minY])
        return ordered[ordered.count / 2]
    }

    init(monitor: MonitorInfo, available: Rect, adaptiveLayout: AdaptiveLayoutConfig?, preferredWidth: CGFloat?) {
        self.monitor = monitor
        self.available = available
        let fullHeight = max(0, available.height - 1)
        if let adaptiveLayout {
            let adaptive = adaptiveWorkspaceRect(
                available: available,
                footprint: TilingFootprint(columns: 1, rows: 1),
                config: adaptiveLayout,
            )
            frame = Rect(
                topLeftX: adaptive.topLeftX,
                topLeftY: adaptive.topLeftY,
                width: adaptive.width,
                height: max(0, adaptive.height - 1),
            )
        } else {
            let width = preferredWidth ?? available.width * 0.66
            frame = Rect(
                topLeftX: available.topLeftX + (available.width - width) / 2,
                topLeftY: available.topLeftY,
                width: width,
                height: fullHeight,
            )
        }
    }

    func clampedHeight(_ requested: CGFloat) -> CGFloat {
        let fullHeight = max(0, available.height - 1)
        return min(fullHeight, max(min(FocusMode.minimumHeight, fullHeight), requested))
    }

    func adjustedFrame(width: CGFloat, heightAdjustment: CGFloat) -> Rect {
        let height = clampedHeight(frame.height + heightAdjustment)
        let origin = centeredWindowOrigin(size: CGSize(width: width, height: height), in: frame)
        return Rect(topLeftX: origin.x, topLeftY: origin.y, width: width, height: height)
    }
}
