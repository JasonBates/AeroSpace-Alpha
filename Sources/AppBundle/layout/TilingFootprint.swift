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
