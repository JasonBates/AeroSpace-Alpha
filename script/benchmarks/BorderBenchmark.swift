
// Compiled with the old and new panel sources by border.sh.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let old = Baseline.FocusedWindowBorderPanel()
let new = FocusedWindowBorderPanel()
let panels: [NSPanel] = [old, new]
for panel in panels {
    panel.alphaValue = 0
    precondition(panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canBecomeMain)
}
let screen = NSScreen.screens[0]
let scale = screen.backingScaleFactor
let center = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
let sample = CGRect(x: center.x - 320, y: center.y - 180, width: 640, height: 360)
print("Main display scale", scale)
@MainActor func update(_ index: Int, _ frame: CGRect, _ radius: Int = 10, _ width: Int = 4, _ opacity: Int = 100, _ inset: Int = 0) {
    if index == 0 {
        old.show(around: frame, style: .init(colorHex: "0xffffe9b3", width: width, opacityPercent: opacity, cornerRadius: radius, inset: inset), level: .floating)
    } else {
        let target = NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
        new.show(around: frame, style: .init(colorHex: "0xffffe9b3", width: width, opacityPercent: opacity, cornerRadius: radius, inset: inset), level: .floating, scale: target?.backingScaleFactor ?? 1)
    }
    panels[index].contentView?.layoutSubtreeIfNeeded()
    panels[index].displayIfNeeded()
    CATransaction.flush()
}
// Render only our own empty border views. Check all four strokes, transparent
// centres, rounded corners, inset, opacity, style changes and hide/show reuse.
for (width, radius, opacity, inset) in [(4, 10, 100, 0), (2, 24, 50, 1), (6, 10, 100, 6)] {
    var corners = [[Int]]()
    for index in [0, 1] {
        let panel = panels[index]
        panel.orderOut(nil)
        update(index, sample, radius, width, opacity, inset)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let delta = CGFloat(inset - width)
        precondition(panel.frame == sample.insetBy(dx: delta, dy: delta))
        let view = panel.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        let pixels = Int(scale) * width
        precondition(w == Int(panel.frame.width * scale))
        func alpha(_ x: Int, _ y: Int) -> Int {
            Int((rep.colorAt(x: x, y: y)!.alphaComponent * 255).rounded())
        }
        precondition(alpha(w / 2, h / 2) == 0 && alpha(0, 0) == 0)
        for d in 0 ..< (pixels + 2) {
            let expected = d < pixels ? 255 * opacity / 100 : 0
            for a in [alpha(d, h / 2), alpha(w - d - 1, h / 2), alpha(w / 2, d), alpha(w / 2, h - d - 1)] {
                precondition(abs(a - expected) <= 2, "Renderer \(index), edge pixel \(d) has alpha \(a), expected \(expected)")
            }
        }
        let side = Int(scale) * (radius + width + 8)
        corners.append((0 ..< (side * side)).map { alpha($0 % side, $0 / side) })
    }
    let diff = zip(corners[0], corners[1]).map { abs($0 - $1) }
    print("width", width, "radius", radius, "edges passed, corner difference (opaque pixel equivalents)", Double(diff.reduce(0, +)) / 255)
}

for scenario in ["steady", "move", "resize", "switch"] {
    var samples = [[Double](), [Double]()]
    for round in 0 ..< 6 {
        for index in round.isMultiple(of: 2) ? [0, 1] : [1, 0] {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            for i in 0 ..< 150 {
                autoreleasepool {
                    var frame = sample
                    var radius = 10
                    switch scenario {
                        case "move": frame.origin.x += CGFloat(i % 90)
                        case "resize": frame.size.width += CGFloat(i % 90)
                        case "switch":
                            if i.isMultiple(of: 2) {
                                frame.origin.x += 120
                                frame.size.width -= 80
                                radius = 24
                            }
                        default: break
                    }
                    let start = DispatchTime.now().uptimeNanoseconds
                    update(index, frame, radius)
                    let duration = Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
                    if i >= 20 { samples[index].append(duration) }
                }
            }
        }
    }
    for index in [0, 1] {
        let values = samples[index].sorted()
        print(scenario, index == 0 ? "SwiftUI" : "Layer", "n", values.count, "median us", values[values.count / 2], "p95 us", values[values.count * 95 / 100])
    }
}
for panel in panels { panel.orderOut(nil) }
