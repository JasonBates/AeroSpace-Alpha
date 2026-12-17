import AppKit

/// Store offsets from the usable top left so changing a display's origin doesn't strand a window.
struct SavedFloatingFrame: Codable, Equatable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat

    init(_ rect: Rect, in bounds: Rect) {
        x = rect.minX - bounds.minX
        y = rect.minY - bounds.minY
        width = rect.width
        height = rect.height
    }

    func restored(in bounds: Rect) -> Rect? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        return floatingFrame(
            center: Point(x: bounds.minX + x + width / 2, y: bounds.minY + y + height / 2),
            size: CGSize(width: width, height: height),
            within: bounds,
        )
    }
}
