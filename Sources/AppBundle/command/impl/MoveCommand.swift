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
        return FullscreenMovement.finish(result, moving: currentWindow, direction: args.direction.val)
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

        let step = FloatingMovement(monitors: globalUnsortedMonitorInfos).plan(
            rect, from: source, toward: args.direction.val, distance: args.floatingPixels.map { CGFloat($0) },
            acrossMonitors: args.boundaries == .allMonitorsOuterFrame, action: args.boundariesAction,
        )
        switch step {
            case .stop: return .succ
            case .reject: return .fail
            case .nudge(let point):
                window.setAxFrame(point, nil, reason: .move)
            case .place(let destination, let frame):
                if destination.rect != source.rect {
                    // Without the workspace change, layout projects the AX move back onto the original monitor.
                    let result = moveWindowToMonitor(
                        window, destination, io,
                        direction: args.direction.val,
                        focusFollowsWindow: globalFocus.windowOrNil == window,
                        failIfNoop: false,
                    )
                    guard result == .succ else { return result }
                }
                window.setAxFrame(frame.topLeftCorner, frame.size == rect.size ? nil : frame.size, reason: .monitorMove)
        }
        return .succ
    }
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
