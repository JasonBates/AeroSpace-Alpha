import AppKit
import SwiftUI

final class FocusedWindowBorderPanel: NSPanel {
    private var hosting: NSHostingView<FocusedWindowBorderView>?
    private var appliedStyle: FocusedWindowBorderStyle?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // The dimmer orders its panels to the front on every layout. An already visible
    // border at the same level would be covered on the next focus change.
    static func overlayLevel(inFocusMode: Bool) -> NSWindow.Level {
        inFocusMode ? NSWindow.Level(rawValue: FocusDimmer.panelLevel.rawValue + 1) : .floating
    }

    @MainActor func show(around windowFrame: CGRect, style: FocusedWindowBorderStyle, inFocusMode: Bool) {
        let desiredLevel = Self.overlayLevel(inFocusMode: inFocusMode)
        if level != desiredLevel { level = desiredLevel }
        let frame = style.panelFrame(around: windowFrame)
        if appliedStyle != style || hosting == nil {
            let baseColor = NSColor(argbHex: style.colorHex) ?? .systemGreen
            let finalColor = baseColor.withAlphaComponent(baseColor.alphaComponent * style.opacityFactor)
            let view = FocusedWindowBorderView(
                color: Color(nsColor: finalColor),
                width: CGFloat(style.width),
                cornerRadius: style.outerRadius,
            )
            if let hosting {
                hosting.rootView = view
            } else {
                let hostingView = NSHostingView(rootView: view)
                hostingView.autoresizingMask = [.width, .height]
                contentView?.addSubview(hostingView)
                hosting = hostingView
            }
            appliedStyle = style
        }
        if self.frame != frame {
            setFrame(frame, display: true)
            hosting?.frame = NSRect(origin: .zero, size: frame.size)
        }
        if !isVisible {
            orderFrontRegardless()
        }
    }
}

struct FocusedWindowBorderView: View {
    let color: Color
    let width: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: width)
    }
}

extension NSColor {
    /// Parse an `0xAARRGGBB` (or `0xRRGGBB`) hex string, matching the format used by JankyBorders (e.g. `0xff12B981`).
    convenience init?(argbHex: String) {
        var str = argbHex.trimmingCharacters(in: .whitespaces).lowercased()
        if str.hasPrefix("0x") { str.removeFirst(2) }
        if str.hasPrefix("#") { str.removeFirst() }
        guard let value = UInt64(str, radix: 16) else { return nil }
        let a: CGFloat
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        switch str.count {
            case 8: // AARRGGBB
                a = CGFloat((value >> 24) & 0xFF) / 255
                r = CGFloat((value >> 16) & 0xFF) / 255
                g = CGFloat((value >> 8) & 0xFF) / 255
                b = CGFloat(value & 0xFF) / 255
            case 6: // RRGGBB
                a = 1
                r = CGFloat((value >> 16) & 0xFF) / 255
                g = CGFloat((value >> 8) & 0xFF) / 255
                b = CGFloat(value & 0xFF) / 255
            default:
                return nil
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
