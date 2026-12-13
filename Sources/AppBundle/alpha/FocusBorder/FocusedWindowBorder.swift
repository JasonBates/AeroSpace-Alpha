import AppKit
import Common

/// A transparent, click-through overlay panel that draws a coloured border around the focused window.
/// A native replacement for JankyBorders for the common "highlight the focused window" case.
/// Upstream PR #2107, reworked here for speed: the frame comes from the WindowServer rather than an
/// Accessibility round trip to the app, the border is redrawn the moment AeroSpace's focus changes
/// rather than after the next layout pass, and it follows the pointer at 60 Hz while a mouse button is
/// held, so a dragged or resized window keeps its border.
@MainActor
final class FocusedWindowBorder {
    static let shared = FocusedWindowBorder()

    private var panel: FocusedWindowBorderPanel?
    private var trackingTimer: Timer?

    /// Redraw for the current focus and config. Cheap: one WindowServer query, no AX.
    func refresh() {
        guard !isUnitTest else { return }
        guard config.focusedWindowBorder,
              let window = globalFocus.windowOrNil,
              window.visualWorkspace?.isVisible == true,
              let placement = FocusBorderPlacement(window: window, draggedId: currentlyManipulatedWithMouseWindowId),
              let nativeId = nativeWindowIdForBorder(window),
              let rect = windowServerFrame(windowId: nativeId),
              placement.accepts(rect)
        else {
            hide()
            return
        }
        let panel = panel ?? FocusedWindowBorderPanel()
        self.panel = panel
        panel.show(
            around: rect.overlayFrame(mainDisplayHeight: mainMonitorInfo.height),
            style: FocusedWindowBorderStyle(
                colorHex: config.focusedWindowBorderColor,
                width: config.focusedWindowBorderWidth,
                opacityPercent: config.focusedWindowBorderOpacity,
                cornerRadius: config.borderCornerRadius(appId: window.app.rawAppBundleId),
                inset: config.focusedWindowBorderInset,
            ),
            inFocusMode: FocusMode.shared.isActive,
        )
    }

    func hide() {
        panel?.orderOut(nil)
    }

    /// While a mouse button is held the focused window may be dragged or resized by the user. AX moved
    /// notifications arrive a few times a second, so the border follows the WindowServer frame instead.
    func startTracking() {
        guard !isUnitTest, config.focusedWindowBorder, trackingTimer == nil else { return }
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            Task.startUnstructured { @MainActor in FocusedWindowBorder.shared.refresh() }
        }
    }

    func stopTracking() {
        trackingTimer?.invalidate()
        trackingTimer = nil
        refresh()
    }
}

@MainActor
func nativeWindowIdForBorder(_ window: Window) -> UInt32? {
    window.lifeStatus == .alive ? window.nativeWindowId : nil
}

/// The window's frame as the WindowServer has it, in AeroSpace's top-left-origin coordinates
private func windowServerFrame(windowId: UInt32) -> Rect? {
    guard let infos = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowId)) as? [[String: Any]],
          let info = infos.first,
          let bounds = info[kCGWindowBounds as String] as? [String: Any],
          let x = bounds["X"] as? CGFloat, let y = bounds["Y"] as? CGFloat,
          let width = bounds["Width"] as? CGFloat, let height = bounds["Height"] as? CGFloat
    else { return nil }
    return Rect(topLeftX: x, topLeftY: y, width: width, height: height)
}
