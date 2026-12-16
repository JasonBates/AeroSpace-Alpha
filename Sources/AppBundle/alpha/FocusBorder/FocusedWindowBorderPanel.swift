import AppKit
import QuartzCore

final class FocusedWindowBorderPanel: NSPanel {
    private let outline = CALayer()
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
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        outline.cornerCurve = .continuous
        contentView?.wantsLayer = true
        contentView?.layer?.addSublayer(outline)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // A border may extend into an outer gap or beyond the visible frame.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func show(around windowFrame: CGRect, style: FocusedWindowBorderStyle, level desiredLevel: NSWindow.Level, scale: CGFloat) {
        if level != desiredLevel { level = desiredLevel }
        let frame = style.panelFrame(around: windowFrame, scale: scale)
        if self.frame != frame {
            setFrame(frame, display: false, animate: false)
        }
        if outline.bounds.size != frame.size || outline.contentsScale != scale || appliedStyle != style {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            outline.contentsScale = scale
            outline.frame = CGRect(origin: .zero, size: frame.size)
            if appliedStyle != style {
                let color = NSColor(argbHex: style.colorHex) ?? .systemGreen
                outline.borderColor = color.withAlphaComponent(color.alphaComponent * style.opacityFactor).cgColor
                outline.borderWidth = CGFloat(style.width)
                outline.cornerRadius = style.outerRadius
                appliedStyle = style
            }
            CATransaction.commit()
        }
        if !isVisible { orderFrontRegardless() }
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
