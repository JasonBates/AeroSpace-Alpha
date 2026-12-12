import AppKit
import Common

struct MoveCommand: Command {
    let args: MoveCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let currentWindow = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        if await shouldFailBecauseFullscreen_nonCancellable(
            window: currentWindow,
            failIfFullscreen: args.failIfFullscreen,
            failIfMacosNativeFullscreen: args.failIfMacosNativeFullscreen,
        ) {
            return .fail
        }
        let result = await move(currentWindow, in: target.workspace, io)
        // Reveal the normal layout in the same pass as the horizontal move.
        // A rejected command must leave fullscreen intact.
        if result == .succ && args.direction.val.orientation == .h {
            currentWindow.isFullscreen = false
        }
        return result
    }

    @MainActor
    private func move(_ currentWindow: Window, in workspace: Workspace, _ io: CmdIo) async -> BinaryExitCode {
        let direction = args.direction.val
        switch currentWindow.windowParentCases {
            case nil: return .fail
            case .tilingContainer(let parent):
                guard let indexOfCurrent = currentWindow.ownIndex(in: .all) else { return .fail(io.err(bugPrompt())) }
                if parent.orientation == direction.orientation,
                   let siblingIndex = parent.inhabitedSiblingIndex(of: indexOfCurrent, in: direction)
                {
                    switch parent.children[siblingIndex].tilingTreeNodeCasesOrDie().resolvedThroughMustBeFlattenedRecursive() {
                        case .tilingContainer(let topLevelSiblingTargetContainer):
                            return deepMoveIn(window: currentWindow, into: topLevelSiblingTargetContainer, moveDirection: direction, io)
                        case .window: // "swap windows"
                            let prevBinding = currentWindow.unbindFromParent()
                            currentWindow.bind(to: parent, adaptiveWeight: prevBinding.adaptiveWeight, index: siblingIndex)
                            return .succ
                    }
                } else {
                    return moveOut(tilingWindow: currentWindow, direction: direction, io, args)
                }
            case .floatingWindowsContainer:
                return await moveFloating(currentWindow, workspace, io)
            case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
                return .fail(io.err(moveOutMacosUnconventionalWindow))
            case .macosPopupWindowsContainer:
                return .fail(io.err(bugPrompt())) // Impossible
        }
    }

    @MainActor
    private func moveFloating(_ window: Window, _ workspace: Workspace, _ io: CmdIo) async -> BinaryExitCode {
        guard workspace.isVisible else { return .fail(io.err("The window's workspace isn't visible")) }
        let source = workspace.workspaceMonitorInfo
        let generation = window.nativeGeometryGeneration
        let revision = window.frameWriteRevision
        guard let rect = try? await window.getAxRect(.cancellable), rect.width > 0, rect.height > 0 else {
            return .fail(io.err("Can't get the floating window position"))
        }
        guard window.nativeGeometryGeneration == generation, window.frameWriteRevision == revision,
              window.lifeStatus == .alive, window.parent === workspace.floatingWindowsContainer,
              workspace.isVisible, workspace.workspaceMonitorInfo.rect == source.rect
        else { return .fail(io.err("The window changed while reading its frame")) }

        let direction = args.direction.val
        let axis = direction.orientation
        let pixels = args.floatingPixels.map { CGFloat($0) } ?? source.rect.getDimension(axis) * 0.1
        guard pixels > 0 else { return .succ }
        let target = args.boundaries == .allMonitorsOuterFrame ? adjacentMonitor(source, rect.center, direction) : nil
        let wrap = target == nil && args.boundariesAction == .wrapAroundAllMonitors
        let sign = CGFloat(direction.focusOffset)
        if target == nil && !wrap {
            // Limit only the leading edge. Reversing a partial crossing must still be a normal nudge.
            let room = direction.isPositive
                ? (source.visibleRect.bottomRightCorner - rect.bottomRightCorner).getProjection(axis)
                : (rect.topLeftCorner - source.visibleRect.topLeftCorner).getProjection(axis)
            if pixels > room && args.boundariesAction == .fail { return .fail }
            if room > 0 { window.setAxFrame(rect.topLeftCorner.addingOffset(axis, sign * min(pixels, room)), nil, reason: .move) }
            return .succ
        }

        // Allow the window to straddle a shared edge until its centre crosses. macOS can pin a title bar
        // to the top of the visible frame, so another upward nudge there must also be able to cross.
        let center = rect.center.addingOffset(axis, sign * pixels)
        let pinned = direction == .up && rect.minY <= source.visibleRect.minY
        // Match layout's monitor choice at fractional coordinates. Beyond an outer edge the nearest
        // monitor is still the source, so wrapping needs the physical bounds instead.
        let staysOnSource = wrap ? source.rect.contains(center) : center.monitorApproximation.rect == source.rect
        if staysOnSource && !pinned {
            window.setAxFrame(rect.topLeftCorner.addingOffset(axis, sign * pixels), nil, reason: .move)
            return .succ
        }

        let destination = target ?? oppositeMonitor(source, rect.center, direction)
        let bounds = destination.visibleRect
        var proposed = center
        if wrap {
            let entry = direction.isPositive ? bounds.topLeftCorner : bounds.bottomRightCorner
            proposed = axis == .h ? Point(x: entry.x, y: center.y) : Point(x: center.x, y: entry.y)
        }
        let frame = floatingFrame(center: proposed, size: rect.size, within: bounds)
        if destination.rect != source.rect {
            // Without the workspace change, layout projects the AX move back onto the original monitor.
            let result = moveWindowToMonitor(
                window, destination, io,
                direction: direction,
                focusFollowsWindow: globalFocus.windowOrNil == window,
                failIfNoop: false,
            )
            guard result == .succ else { return result }
        }
        window.setAxFrame(frame.topLeftCorner, frame.size == rect.size ? nil : frame.size, reason: .monitorMove)
        return .succ
    }
}

// Follow the window centre's line of travel. A long nudge must not skip a narrow neighbour,
// and a display offset from that line must not attract the window across empty space.
@MainActor private func adjacentMonitor(_ source: MonitorInfo, _ center: Point, _ direction: CardinalDirection) -> MonitorInfo? {
    let edge: Point = switch direction {
        case .left: Point(x: source.rect.minX - 1, y: center.y)
        case .right: Point(x: source.rect.maxX, y: center.y)
        case .up: Point(x: center.x, y: source.rect.minY - 1)
        case .down: Point(x: center.x, y: source.rect.maxY)
    }
    return globalUnsortedMonitorInfos.first { $0.rect.contains(edge) }
}

@MainActor private func oppositeMonitor(_ source: MonitorInfo, _ center: Point, _ direction: CardinalDirection) -> MonitorInfo {
    let axis = direction.orientation
    let line = globalUnsortedMonitorInfos.filter {
        let point = axis == .h ? Point(x: $0.rect.minX, y: center.y) : Point(x: center.x, y: $0.rect.minY)
        return $0.rect.contains(point)
    }
    return line.minBy { $0.rect.topLeftCorner.getProjection(axis) * CGFloat(direction.focusOffset) } ?? source
}

@MainActor private func hitWorkspaceBoundaries(
    _ window: Window,
    _ workspace: Workspace,
    _ io: CmdIo,
    _ args: MoveCmdArgs,
    _ direction: CardinalDirection,
) -> BinaryExitCode {
    switch args.boundaries {
        case .workspace:
            switch args.boundariesAction {
                case .stop: return .succ
                case .fail: return .fail
                case .createImplicitContainer:
                    createImplicitContainerAndMoveWindow(window, workspace, direction)
                    return .succ
                case .wrapAroundAllMonitors:
                    return .fail(io.err("Must be discarded by args parser"))
            }
        case .allMonitorsOuterFrame:
            let currentMonitor = workspace.workspaceMonitorInfo
            guard let (monitors, index) = currentMonitor.findRelativeMonitor(inDirection: direction) else {
                return .fail(io.err(bugPrompt("Should never happen. Can't find the current monitor")))
            }

            if let targetMonitor = monitors.getOrNil(atIndex: index) {
                if args.tileBeforeMonitor,
                   workspace.rootTilingContainer.orientation != direction.orientation,
                   workspace.rootTilingContainer.allInhabitedLeafWindowsRecursive.lazy
                       .filter({ !$0.isAwaitingOnWindowDetected })
                       .prefix(2).count == 2
                {
                    createImplicitContainerAndMoveWindow(window, workspace, direction)
                    return .succ
                }
                return moveWindowToMonitor(
                    window,
                    targetMonitor,
                    io,
                    direction: direction,
                    focusFollowsWindow: globalFocus.windowOrNil == window,
                    failIfNoop: false,
                )
            } else {
                guard let wrapped = monitors.get(wrappingIndex: index) else { return .fail(io.err(bugPrompt("\(index) \(monitors)"))) }
                return hitAllMonitorsOuterFrameBoundaries(window, workspace, io, args, direction, wrapped)
            }
    }
}

@MainActor private func hitAllMonitorsOuterFrameBoundaries(
    _ window: Window,
    _ workspace: Workspace,
    _ io: CmdIo,
    _ args: MoveCmdArgs,
    _ direction: CardinalDirection,
    _ wrappedMonitor: MonitorInfo,
) -> BinaryExitCode {
    switch args.boundariesAction {
        case .stop: return .succ
        case .fail: return .fail
        case .createImplicitContainer:
            createImplicitContainerAndMoveWindow(window, workspace, direction)
            return .succ
        case .wrapAroundAllMonitors:
            if wrappedMonitor.rect.topLeftCorner == workspace.workspaceMonitorInfo.rect.topLeftCorner {
                return wrapAroundTheWorkspace(window, workspace, direction)
            }

            return moveWindowToMonitor(
                window,
                wrappedMonitor,
                io,
                direction: direction,
                focusFollowsWindow: globalFocus.windowOrNil == window,
                failIfNoop: false,
            )
    }
}

@MainActor private func wrapAroundTheWorkspace(
    _ window: Window,
    _ workspace: Workspace,
    _ direction: CardinalDirection,
) -> BinaryExitCode {
    if workspace.rootTilingContainer.orientation == direction.orientation {
        window.bind(
            to: workspace.rootTilingContainer,
            adaptiveWeight: WEIGHT_AUTO,
            index: direction.isPositive ? 0 : INDEX_BIND_LAST,
        )
    } else {
        createImplicitContainerAndMoveWindow(window, workspace, direction.opposite)
    }
    return .succ
}

private let moveOutMacosUnconventionalWindow = "moving macOS fullscreen, minimized windows and windows of hidden apps isn't yet supported. This behavior is subject to change"

@MainActor private func moveOut(
    tilingWindow window: Window,
    direction: CardinalDirection,
    _ io: CmdIo,
    _ args: MoveCmdArgs,
) -> BinaryExitCode {
    let proposedSibling = window.parents.first(where: { proposedSibling in
        return switch proposedSibling.parent?.cases {
            case .tilingContainer(let proposedParent):
                switch proposedParent.lifeStatus {
                    case .alive: proposedParent.orientation == direction.orientation
                    case .mustBeFlattened, .deadOrInvisible: false
                }
            // Stop searching: we have hit the workspace
            case nil, .workspace: true
            // Impossible: tilingContainer's parent can only be a workspace or tilingContainer
            case .floatingWindowsContainer,
                 .macosMinimizedWindowsContainer,
                 .monitor,
                 .workspacesContainer,
                 .macosFullscreenWindowsContainer,
                 .macosHiddenAppsWindowsContainer,
                 .macosPopupWindowsContainer: true
        }
    }) as? TilingContainer
    guard let proposedSibling else { return .fail(io.err(bugPrompt())) } // Impossible
    switch proposedSibling.tilingContainerParentCases {
        case .unbound: return .fail
        case .tilingContainer(let parent):
            check(parent.orientation == direction.orientation)
            guard let ownIndex = proposedSibling.ownIndex(in: .all) else { return .fail(io.err(bugPrompt())) }
            window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: ownIndex + direction.insertionOffset)
            return .succ
        case .workspace(let parent):
            return hitWorkspaceBoundaries(window, parent, io, args, direction)
    }
}

@MainActor private func createImplicitContainerAndMoveWindow(
    _ window: Window,
    _ workspace: Workspace,
    _ direction: CardinalDirection,
) {
    let prevRoot = workspace.rootTilingContainer
    prevRoot.unbindFromParent()
    // Force tiles layout
    _ = TilingContainer(parent: workspace, adaptiveWeight: WEIGHT_AUTO, direction.orientation, .tiles, index: 0)
    check(prevRoot != workspace.rootTilingContainer)
    prevRoot.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: 0)
    window.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: direction.insertionOffset)
}

@MainActor func deepMoveIn(window: Window, into container: TilingContainer, moveDirection: CardinalDirection, _ io: CmdIo) -> BinaryExitCode {
    let deepTarget = container.tilingTreeNodeCasesOrDie().findDeepMoveInTargetRecursive(moveDirection.orientation)
    switch deepTarget {
        case .tilingContainer(let deepTarget):
            window.bind(to: deepTarget, adaptiveWeight: WEIGHT_AUTO, index: 0)
        case .window(let deepTarget):
            guard let (parent, deepTargetIndex) = deepTarget.nearestAliveTilingParent() else { return .fail(io.err(bugPrompt())) }
            window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: deepTargetIndex + 1)
    }
    return .succ
}

extension TilingTreeNodeCases {
    @MainActor fileprivate func findDeepMoveInTargetRecursive(_ orientation: Orientation) -> TilingTreeNodeCases {
        switch self {
            case .window:
                self
            case .tilingContainer(let container):
                switch container.lifeStatus {
                    case .alive where container.orientation == orientation:
                        .tilingContainer(container)
                    case .alive, .mustBeFlattened:
                        container.mostRecentInhabitedChild.orDie("Inhabited containers must have at least one inhabited child")
                            .tilingTreeNodeCasesOrDie()
                            .findDeepMoveInTargetRecursive(orientation)
                    case .deadOrInvisible:
                        die("Tombstone containers are skipped by the callers")
                }
        }
    }
}

func shouldFailBecauseFullscreen_nonCancellable(
    window: Window,
    failIfFullscreen: Bool,
    failIfMacosNativeFullscreen: Bool,
) async -> Bool {
    if failIfFullscreen && window.isFullscreen {
        return true
    }
    if failIfMacosNativeFullscreen {
        if true == (try? await window.isMacosFullscreen(.nonCancellable)) {
            return true
        }
    }
    return false
}
