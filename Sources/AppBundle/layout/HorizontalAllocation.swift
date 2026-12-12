import Common
import Foundation

let horizontalGeometryEpsilon: CGFloat = 0.000_001

func effectiveHorizontalGap(configuredGap: CGFloat, width: CGFloat, childCount: Int) -> CGFloat {
    guard configuredGap > 0, childCount > 1 else { return configuredGap }
    let maximumGap = max(0, (width - CGFloat(childCount)) / CGFloat(childCount - 1))
    return min(configuredGap, maximumGap)
}

@MainActor
func accordionHorizontalPadding(
    _ container: TilingContainer,
    children: [TreeNode],
    index: Int,
) -> (left: CGFloat, right: CGFloat) {
    guard container.orientation == .h else { return (0, 0) }
    let padding = CGFloat(config.accordionPadding)
    let mruIndex = children.firstIndex { $0 === container.mostRecentChild } ?? 0
    return accordionPadding(index: index, count: children.count, recent: mruIndex, padding: padding)
}

@MainActor
func minimumTiledPhysicalWidth(
    _ node: TreeNode,
    minimumWindowWidth: CGFloat,
    horizontalGap: CGFloat,
) -> CGFloat {
    if let window = node as? Window { return window.tiledMinimumWidth(floor: minimumWindowWidth) }
    guard let container = node as? TilingContainer else { return minimumWindowWidth }
    let children = tiledParticipatingChildren(container)
    guard !children.isEmpty else { return 1 }
    let childMinimums = children.map {
        minimumTiledPhysicalWidth(
            $0,
            minimumWindowWidth: minimumWindowWidth,
            horizontalGap: horizontalGap,
        )
    }
    switch container.layout {
        case .tiles where container.orientation == .h:
            return max(
                1,
                childMinimums.reduce(0, +) + horizontalGap * CGFloat(children.count - 1),
            )
        case .tiles:
            return childMinimums.max() ?? 1
        case .accordion:
            return children.indices.lazy.map { index in
                let padding = accordionHorizontalPadding(container, children: children, index: index)
                return childMinimums[index] + padding.left + padding.right
            }.max() ?? 1
    }
}

func lowerBoundedHorizontalAllocation(
    desired: [CGFloat],
    minimums: [CGFloat],
    total: CGFloat,
) -> [CGFloat] {
    guard !desired.isEmpty else { return [] }
    var result = Array(repeating: CGFloat(0), count: desired.count)
    var active = Array(desired.indices)
    var remaining = total
    while !active.isEmpty {
        let desiredTotal = active.reduce(CGFloat(0)) { result, index in
            result + max(horizontalGeometryEpsilon, desired[index])
        }
        let belowMinimum = active.filter { index in
            remaining * max(horizontalGeometryEpsilon, desired[index]) / desiredTotal < minimums[index]
        }
        if belowMinimum.isEmpty {
            for index in active {
                result[index] = remaining * max(horizontalGeometryEpsilon, desired[index]) / desiredTotal
            }
            break
        }
        for index in belowMinimum {
            result[index] = minimums[index]
            remaining -= minimums[index]
        }
        active.removeAll { belowMinimum.contains($0) }
    }
    return result
}

func horizontalTileWeights(
    desired: [CGFloat],
    minimums: [CGFloat],
    width: CGFloat,
    gap: CGFloat,
) -> [CGFloat] {
    guard desired.count > 1 else { return desired }
    let insets = desired.indices.map { tileInset(index: $0, count: desired.count, gap: gap) }
    // Non-adaptive layouts respect learned floors only while they fit. A much smaller
    // display can collapse a tile, so scale the previous split in that case.
    let minimumRaw = zip(minimums, insets).map(+)
    let delta = (width - desired.reduce(0, +)) / CGFloat(desired.count)
    let projected = desired.map { $0 + delta }
    let tileFloor = min(1, width / CGFloat(desired.count))
    let geometricMinimums = insets.map { $0 + tileFloor }
    let floors = minimumRaw.reduce(0, +) <= width ? minimumRaw : geometricMinimums
    guard zip(projected, floors).contains(where: { $0 < $1 - horizontalGeometryEpsilon }) else { return desired }
    let wouldCollapse = zip(projected, geometricMinimums).contains { $0 < $1 - horizontalGeometryEpsilon }
    return lowerBoundedHorizontalAllocation(desired: wouldCollapse ? desired : projected, minimums: floors, total: width)
}
