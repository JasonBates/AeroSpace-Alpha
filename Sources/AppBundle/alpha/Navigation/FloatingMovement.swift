import Common
import Foundation

/// One geometry snapshot for both the shared edge and the centre crossing.
/// No window lookup or native frame write is needed to decide the move.
struct FloatingMovement {
    enum Step {
        case stop
        case reject
        case nudge(Point)
        case place(MonitorInfo, Rect)
    }

    let monitors: [MonitorInfo]

    func plan(
        _ rect: Rect, from source: MonitorInfo, toward direction: CardinalDirection,
        distance: CGFloat?, acrossMonitors: Bool, action: MoveCmdArgs.WhenBoundariesCrossed,
    ) -> Step {
        let axis = direction.orientation
        let pixels = distance ?? source.rect.getDimension(axis) * 0.1
        guard pixels > 0 else { return .stop }
        let target = acrossMonitors ? adjacentMonitor(source, rect.center, direction) : nil
        let wrap = target == nil && action == .wrapAroundAllMonitors
        let sign = CGFloat(direction.focusOffset)
        if target == nil && !wrap {
            // Limit only the leading edge. Reversing a partial crossing must still be a normal nudge.
            let room = direction.isPositive
                ? (source.visibleRect.bottomRightCorner - rect.bottomRightCorner).getProjection(axis)
                : (rect.topLeftCorner - source.visibleRect.topLeftCorner).getProjection(axis)
            if pixels > room && action == .fail { return .reject }
            guard room > 0 else { return .stop }
            return .nudge(rect.topLeftCorner.addingOffset(axis, sign * min(pixels, room)))
        }

        // Allow the window to straddle a shared edge until its centre crosses. macOS can pin a title bar
        // to the top of the visible frame, so another upward nudge there must also be able to cross.
        let center = rect.center.addingOffset(axis, sign * pixels)
        let pinned = direction == .up && rect.minY <= source.visibleRect.minY
        // Match layout's monitor choice at fractional coordinates. Beyond an outer edge the nearest
        // monitor is still the source, so wrapping needs the physical bounds instead.
        let staysOnSource = wrap
            ? source.rect.contains(center)
            : monitors.minBy { center.distance(toOuterFrame: $0.rect) }?.rect == source.rect
        if staysOnSource && !pinned {
            return .nudge(rect.topLeftCorner.addingOffset(axis, sign * pixels))
        }

        let destination = target ?? oppositeMonitor(source, rect.center, direction)
        let bounds = destination.visibleRect
        var proposed = center
        if wrap {
            let entry = direction.isPositive ? bounds.topLeftCorner : bounds.bottomRightCorner
            proposed = axis == .h ? Point(x: entry.x, y: center.y) : Point(x: center.x, y: entry.y)
        }
        let frame = floatingFrame(center: proposed, size: rect.size, within: bounds)
        return .place(destination, frame)
    }

    // Follow the window centre's line of travel. A long nudge must not skip a narrow neighbour,
    // and a display offset from that line must not attract the window across empty space.
    private func adjacentMonitor(_ source: MonitorInfo, _ center: Point, _ direction: CardinalDirection) -> MonitorInfo? {
        let edge: Point = switch direction {
            case .left: Point(x: source.rect.minX - 1, y: center.y)
            case .right: Point(x: source.rect.maxX, y: center.y)
            case .up: Point(x: center.x, y: source.rect.minY - 1)
            case .down: Point(x: center.x, y: source.rect.maxY)
        }
        return monitors.first { $0.rect.contains(edge) }
    }

    private func oppositeMonitor(_ source: MonitorInfo, _ center: Point, _ direction: CardinalDirection) -> MonitorInfo {
        let axis = direction.orientation
        let line = monitors.filter {
            let point = axis == .h ? Point(x: $0.rect.minX, y: center.y) : Point(x: center.x, y: $0.rect.minY)
            return $0.rect.contains(point)
        }
        return line.minBy { $0.rect.topLeftCorner.getProjection(axis) * CGFloat(direction.focusOffset) } ?? source
    }
}
