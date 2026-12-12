import Foundation

extension Rect {
    /// Focus overlays use AppKit screen coordinates. Windows use the main display's top left.
    func overlayFrame(mainDisplayHeight: CGFloat) -> CGRect {
        CGRect(x: minX, y: mainDisplayHeight - maxY, width: width, height: height)
    }
}
