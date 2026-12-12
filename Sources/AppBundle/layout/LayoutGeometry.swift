import Common
import Foundation

/// The virtual rectangle includes the tile's share of the gaps. Dragging and resizing use it
/// even if a focus or fullscreen override changes the rectangle we send to the window.
struct LayoutRegion: Equatable {
    let physical: Rect
    let virtual: Rect

    static func workspace(_ bounds: Rect) -> Self {
        // macOS may refuse the full width of the upper screen when a narrower display sits
        // immediately below it. Keep the historic one-point inset only on the physical frame.
        var physical = bounds
        physical.height -= 1
        return Self(physical: physical, virtual: bounds)
    }

    func tiles(axis: Orientation, weights: [CGFloat], gap: CGFloat, adaptive: Bool) -> [Self] {
        var point = physical.topLeftCorner
        var virtualPoint = virtual.topLeftCorner
        return weights.indices.map { index in
            let weight = weights[index]
            let content = weight - tileInset(index: index, count: weights.count, gap: gap)
            let origin = index == 0 ? point : point.addingOffset(axis, gap / 2)
            let width = axis == .h ? content : physical.width
            let region = Self(
                physical: Rect(
                    topLeftX: origin.x,
                    topLeftY: origin.y,
                    width: adaptive ? max(1, width) : width,
                    height: axis == .v ? max(0.000_001, content) : physical.height,
                ),
                virtual: Rect(
                    topLeftX: virtualPoint.x,
                    topLeftY: virtualPoint.y,
                    width: axis == .h ? weight : physical.width,
                    height: axis == .v ? weight : physical.height,
                ),
            )
            point = point.addingOffset(axis, weight)
            virtualPoint = virtualPoint.addingOffset(axis, weight)
            return region
        }
    }

    func accordion(axis: Orientation, leading: CGFloat, trailing: CGFloat) -> Self {
        let origin = physical.topLeftCorner.addingOffset(axis, leading)
        return Self(
            physical: Rect(
                topLeftX: origin.x,
                topLeftY: origin.y,
                width: axis == .h ? physical.width - trailing - leading : physical.width,
                height: axis == .v ? max(0.000_001, physical.height - leading - trailing) : physical.height,
            ),
            virtual: virtual,
        )
    }
}

func accordionPadding(index: Int, count: Int, recent: Int, padding: CGFloat) -> (CGFloat, CGFloat) {
    switch index {
        case 0 where count == 1: (0, 0)
        case 0: (0, padding)
        case count - 1: (padding, 0)
        case recent - 1: (0, 2 * padding)
        case recent + 1: (2 * padding, 0)
        default: (padding, padding)
    }
}

func tileInset(index: Int, count: Int, gap: CGFloat) -> CGFloat {
    guard count > 1 else { return 0 }
    return gap - (index == 0 ? gap / 2 : 0) - (index == count - 1 ? gap / 2 : 0)
}

/// Preserve an adaptive split when its container changes size. When scaling the whole tile
/// would leave no content, scale the content alone and put each fixed gap back afterwards.
func adaptiveTileWeights(
    _ weights: [CGFloat],
    dimension: CGFloat,
    gap: CGFloat,
    sameChildrenResized: Bool,
) -> [CGFloat] {
    let total = weights.reduce(0, +)
    guard total > 0, weights.allSatisfy({ $0 > 0 }) else { return weights }
    let delta = (dimension - total) / CGFloat(weights.count)
    guard sameChildrenResized || weights.indices.contains(where: { index in
        weights[index] + delta <= tileInset(index: index, count: weights.count, gap: gap)
    }) else { return weights }

    let scale = dimension / total
    let proportional = weights.map { $0 * scale }
    let insets = weights.indices.map { tileInset(index: $0, count: weights.count, gap: gap) }
    guard zip(proportional, insets).contains(where: { $0 <= $1 }) else { return proportional }
    let content = zip(weights, insets).map(-)
    let available = dimension - insets.reduce(0, +)
    let totalContent = content.reduce(0, +)
    guard available > 0, totalContent > 0, content.allSatisfy({ $0 > 0 }) else { return proportional }
    let contentScale = available / totalContent
    return zip(content, insets).map { weight, inset in inset + weight * contentScale }
}

enum TiledPlacement: Equatable {
    case tile(Rect)
    case focus(Rect)
    case fullscreen(Rect)

    init(tile: Rect, focus: Rect?, fullscreen: Rect?) {
        if let focus {
            self = .focus(focus)
        } else if let fullscreen {
            self = .fullscreen(fullscreen)
        } else {
            self = .tile(tile)
        }
    }
}

/// A floating window may only need a position change. Resizing it as well would clobber a
/// user resize that happened after the observation. A fullscreen override wins over a move.
enum FloatingPlacement: Equatable {
    case unchanged
    case focus(Rect)
    case restore(Rect)
    case fullscreen(Rect)
    case move(Point)
    case remember(Rect)

    init(
        observed: Rect?,
        bounds: Rect,
        otherDisplay: Rect?,
        focus: Rect?,
        fullscreen: Rect?,
        visible: Bool,
        pending: SavedFloatingFrame?,
    ) {
        if let focus {
            self = .focus(focus)
        } else if let fullscreen {
            self = .fullscreen(fullscreen)
        } else if visible, let restored = pending?.restored(in: bounds) {
            self = .restore(restored)
        } else if let observed, let source = otherDisplay {
            guard source.width > 0, source.height > 0 else {
                self = .unchanged
                return
            }
            let x = (observed.minX - source.minX) / source.width
            let y = (observed.minY - source.minY) / source.height
            self = .move(Point(
                x: (bounds.minX + x * bounds.width).coerce(in: bounds.minX ... max(bounds.minX, bounds.maxX - observed.width)),
                y: (bounds.minY + y * bounds.height).coerce(in: bounds.minY ... max(bounds.minY, bounds.maxY - observed.height)),
            ))
        } else if visible, let observed, observed.width > 0, observed.height > 0 {
            self = .remember(observed)
        } else {
            self = .unchanged
        }
    }
}
