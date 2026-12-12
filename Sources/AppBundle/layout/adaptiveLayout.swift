import AppKit
import Common

struct TilingFootprint: Equatable {
    let columns: Int
    let rows: Int
}

extension TreeNode {
    @MainActor
    var tilingFootprint: TilingFootprint? {
        switch nodeCases {
            case .window(let window):
                return window.isAwaitingOnWindowDetected || window.lifeStatus != .alive ? nil : TilingFootprint(columns: 1, rows: 1)
            case .tilingContainer(let container):
                guard container.lifeStatus.isInhabited else { return nil }
                let childFootprints = container.children.compactMap(\.tilingFootprint)
                guard !childFootprints.isEmpty else { return nil }
                if container.layout == .accordion {
                    return TilingFootprint(
                        columns: childFootprints.map(\.columns).max().orDie(),
                        rows: childFootprints.map(\.rows).max().orDie(),
                    )
                }
                return switch container.orientation {
                    case .h: TilingFootprint(
                            columns: childFootprints.reduce(0) { $0 + $1.columns },
                            rows: childFootprints.map(\.rows).max().orDie(),
                        )
                    case .v: TilingFootprint(
                            columns: childFootprints.map(\.columns).max().orDie(),
                            rows: childFootprints.reduce(0) { $0 + $1.rows },
                        )
                }
            case .workspace, .floatingWindowsContainer, .macosMinimizedWindowsContainer,
                 .macosFullscreenWindowsContainer, .macosPopupWindowsContainer,
                 .macosHiddenAppsWindowsContainer, .monitor, .workspacesContainer:
                return nil
        }
    }
}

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

/// `resize --independent` widens or narrows one column and leaves its siblings alone, so the layout
/// as a whole ends up wider or narrower than `adaptiveWorkspaceRect` makes it. The difference is kept
/// here. It belongs to the column count it was made for: a layout with more or fewer columns starts
/// from its normal width again.
struct AdaptiveWidthAdjustment: Equatable {
    let columns: Int
    let delta: CGFloat
}

extension Workspace {
    @MainActor
    var loneAdaptiveWindow: Window? {
        rootTilingContainer.allInhabitedLeafWindowsRecursive.filter { !$0.isAwaitingOnWindowDetected }.singleOrNil()
    }

    /// The width of `adaptiveWorkspaceRect`, changed by this workspace's `adaptiveWidthAdjustment`
    @MainActor
    func adaptiveAdjustedNormalWidth(normalWidth: CGFloat, availableWidth: CGFloat, footprint: TilingFootprint) -> CGFloat {
        guard let adjustment = adaptiveWidthAdjustment, adjustment.columns == footprint.columns else { return normalWidth }
        return min(availableWidth, max(min(1, availableWidth), normalWidth + adjustment.delta))
    }
}
