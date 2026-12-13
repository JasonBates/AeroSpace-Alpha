import Common
import Foundation

/// Cached proportions belong to the current container topology. Normalizing a
/// single child into the root must clear that root’s old proportions.
struct AdaptiveLayoutProportionCache: Equatable {
    let orientation: Orientation
    let layout: Layout
    let participatingChildren: [ObjectIdentifier]
    let dimension: CGFloat
    let adaptiveLayoutEnabled: Bool
}

private let proportionKey = TreeNodeLocal<AdaptiveLayoutProportionCache>()

extension TilingContainer {
    var adaptiveLayoutProportionCache: AdaptiveLayoutProportionCache? {
        get { getUserData(key: proportionKey) }
        set {
            if let newValue {
                putUserData(key: proportionKey, data: newValue)
            } else {
                cleanUserData(key: proportionKey)
            }
        }
    }

    /// Invisible placeholders retain their logical share while visible children fill the display.
    @MainActor
    func projectedWeights(children: [TreeNode], dimension: CGFloat) -> [CGFloat] {
        let weights = children.map { $0.getWeight(orientation) }
        let total = weights.reduce(0, +)
        guard children.count != self.children.count, total > 0 else { return weights }
        return weights.map { $0 * dimension / total }
    }

    /// Store intentional visible resizing in the retained pool, leaving invisible siblings untouched.
    @MainActor
    func setResizeWeights(children: [TreeNode], weights: [CGFloat]) {
        let retainedTotal = children.reduce(CGFloat.zero) { $0 + $1.getWeight(orientation) }
        let displayedTotal = weights.reduce(0, +)
        let scale = children.count != self.children.count && displayedTotal > 0 ? retainedTotal / displayedTotal : 1
        for (child, weight) in zip(children, weights) {
            child.setWeight(orientation, weight * scale)
        }
    }
}
