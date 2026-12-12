import Common
import Foundation

func adaptiveWorkspaceRect(
    available: Rect,
    footprint: TilingFootprint,
    config: AdaptiveLayoutConfig,
) -> Rect {
    let widthPercent = switch footprint.columns {
        case 1 where footprint.rows >= 2: config.twoColumnWidthPercent
        case 1: config.oneColumnWidthPercent
        case 2: config.twoColumnWidthPercent
        default: 100
    }
    let heightPercent = footprint.rows == 1 ? config.singleRowHeightPercent : 100
    let width = available.width * CGFloat(widthPercent) / 100
    let height = available.height * CGFloat(heightPercent) / 100
    return Rect(
        topLeftX: available.topLeftX + (available.width - width) / 2,
        topLeftY: available.topLeftY + (available.height - height) / 2,
        width: width,
        height: height,
    )
}

extension Workspace {
    @MainActor
    var loneAdaptiveWindow: Window? {
        rootTilingContainer.allInhabitedLeafWindowsRecursive.filter { !$0.isAwaitingOnWindowDetected }.singleOrNil()
    }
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
