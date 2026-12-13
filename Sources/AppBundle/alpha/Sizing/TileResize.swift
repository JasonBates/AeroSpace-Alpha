import Common
import Foundation

enum ResizeAmount {
    case absolute(CGFloat)
    case change(CGFloat)

    func requestedSize(_ current: CGFloat) -> CGFloat {
        switch self {
            case .absolute(let size): size
            case .change(let delta): current + delta
        }
    }

    func delta(from current: CGFloat) -> CGFloat {
        switch self {
            case .absolute(let size): size - current
            case .change(let delta): delta
        }
    }
}

/// A tile can belong to several splits. Commands use the nearest live split on the
/// requested axis. Edge drags can also reach a split above a single-child container.
@MainActor
struct TileResizeTarget {
    let node: TreeNode
    let parent: TilingContainer

    static func nearest(to window: Window, axis: Orientation?, liveOnly: Bool = true) -> Self? {
        for node in window.parentsWithSelf {
            guard let parent = node.parent as? TilingContainer, parent.layout == .tiles,
                  !liveOnly || parent.lifeStatus == .alive, axis == nil || parent.orientation == axis else { continue }
            return Self(node: node, parent: parent)
        }
        return nil
    }

    static func adjacent(to window: Window, toward direction: CardinalDirection) -> Self? {
        guard let (parent, index, _) = window.closestParent(hasInhabitedChildrenInDirection: direction, withLayout: .tiles) else { return nil }
        return Self(node: parent.children[index], parent: parent)
    }
}

/// A command borrows from all siblings. A dragged divider borrows only
/// from siblings on its side, in either orientation.
enum ResizeDonors {
    case all
    case toward(CardinalDirection)

    func includes(_ index: Int, relativeTo target: Int) -> Bool {
        switch self {
            case .all: index != target
            case .toward(let edge): edge.isPositive ? index > target : index < target
        }
    }
}

/// A repeated drag always starts from the same weights. A one-shot command uses
/// the currently intended heights, including any changes awaiting a layout pass.
@MainActor
struct RowResize {
    private let target: TileResizeTarget
    private let height: CGFloat
    private let donors: [Int]?
    private let weights: [CGFloat]?

    init?(_ target: TileResizeTarget, in workspace: Workspace, donors selection: ResizeDonors = .all) {
        self.target = target
        if case .toward = selection {
            let children = tiledParticipatingChildren(target.parent)
            guard let i = children.firstIndex(of: target.node) else { return nil }
            let indices = children.indices.filter { selection.includes($0, relativeTo: i) }
            guard !indices.isEmpty else { return nil }
            donors = indices
            let raw = children.map { $0.lastAppliedLayoutVirtualRect?.height ?? $0.getWeight(.v) }
            weights = intendedTiledVerticalWeights(parent: target.parent, workspace: workspace, desiredWeights: raw) ?? raw
        } else {
            donors = nil
            weights = nil
        }
        guard let height = tiledPhysicalHeight(node: target.node, parent: target.parent, workspace: workspace, desiredWeights: weights) else { return nil }
        self.height = height
    }

    func apply(_ amount: ResizeAmount, in workspace: Workspace) -> CGFloat? {
        resizeTiledVertically(
            node: target.node,
            parent: target.parent,
            requestedPhysicalHeight: amount.requestedSize(height),
            workspace: workspace,
            donorIndices: donors,
            baselineWeights: weights,
        )?.acceptedDelta
    }
}

/// Ordinary horizontal resize. Commands draw from both sides while an edge drag
/// draws only from the side being moved. Neither may consume hidden siblings' shares.
@MainActor
struct ColumnSplit {
    private let target: TileResizeTarget
    private let initial: CGFloat
    private let donors: [(node: TreeNode, weight: CGFloat)]
    private let scale: CGFloat

    init(_ target: TileResizeTarget, donors selection: ResizeDonors = .all) {
        self.target = target
        let parent = target.parent
        let visible = tiledParticipatingChildren(parent)
        let hidden = visible.count != parent.children.count
        let children = hidden && visible.contains(target.node) ? visible : parent.inhabitedChildren
        let width = parent.lastAppliedLayoutPhysicalRect?.width ?? 0
        let retained = hidden ? visible.reduce(CGFloat.zero) { $0 + $1.getWeight(.h) } : 0
        scale = width > 0 && retained > 0 ? retained / width : 1
        func baseline(_ node: TreeNode) -> CGFloat {
            if !hidden, case .toward = selection, let frame = node.lastAppliedLayoutVirtualRect { return frame.width }
            return node.getWeight(.h)
        }
        initial = baseline(target.node)
        let index = children.firstIndex(of: target.node)
        donors = children.enumerated().compactMap { i, node in
            guard node !== target.node else { return nil }
            if let index, !selection.includes(i, relativeTo: index) { return nil }
            return (node, baseline(node))
        }
    }

    func apply(_ amount: ResizeAmount) -> Bool {
        let delta = amount.delta(from: initial / scale)
        guard let share = delta.div(donors.count) else { return false }
        for donor in donors {
            donor.node.setWeight(.h, donor.weight - share * scale)
        }
        moveTarget(by: delta)
        return true
    }

    func moveTarget(by delta: CGFloat) {
        target.node.setWeight(.h, initial + delta * scale)
    }
}
