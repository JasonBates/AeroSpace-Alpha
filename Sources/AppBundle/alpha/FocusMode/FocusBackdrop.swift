import Foundation

/// Every screen has its own panel. A window spanning an edge opens a different cutout on each.
struct FocusBackdrop {
    private let windowFrame: CGRect

    init(windowRect: Rect, mainDisplayHeight: CGFloat) {
        windowFrame = windowRect.overlayFrame(mainDisplayHeight: mainDisplayHeight)
    }

    func cutout(on screen: CGRect, bounds: CGRect) -> CGRect {
        windowFrame.offsetBy(dx: -screen.minX, dy: -screen.minY).intersection(bounds)
    }
}
