import AppKit
import Common

struct ListWindowsCommand: Command {
    let args: ListWindowsCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    // Only unfiltered inventories can read the settled tree. Focus needs a fresh
    // native observation, and title lookups query each application over AX.
    var canReadSettledModel: Bool {
        let filters = args.filteringFlags
        guard filters.monitors == [.all], !filters.focused, filters.workspaces.isEmpty,
              filters.pidFilter == nil, filters.appIdFilter == nil else { return false }
        if args.outputOnlyCount { return true }
        let format = args.format
        return !format.contains(.interVar(.formatVar(.window(.windowTitle)))) &&
            !format.contains(.interVar(.formatVar(.workspace(.workspaceFocused)))) &&
            !format.contains(.interVar(.formatVar(.workspace(.workspaceRootContainerLayout))))
    }

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        var windows: [Window] = []

        if args.filteringFlags.focused {
            switch globalFocus.windowOrNil {
                case let window?: windows = [window]
                case nil: return .fail(io.err(noWindowIsFocused))
            }
        } else {
            var workspaces: Set<Workspace> = args.filteringFlags.workspaces.isEmpty
                ? Workspace.all.toSet()
                : args.filteringFlags.workspaces
                    .flatMap { filter in
                        switch filter {
                            case .focused: [globalFocus.workspace]
                            case .visible: Workspace.all.filter(\.isVisible)
                            case .name(let name): [Workspace.get(byName: name.raw)]
                        }
                    }
                    .toSet()
            if !args.filteringFlags.monitors.isEmpty {
                let monitors: Set<Point> = args.filteringFlags.monitors.resolveMonitors(io)
                if monitors.isEmpty { return .fail }
                workspaces = workspaces.filter { monitors.contains($0.workspaceMonitorInfo.rect.topLeftCorner) }
            }
            windows = workspaces.flatMap(\.allInhabitedLeafWindowsRecursive)
            if let pid = args.filteringFlags.pidFilter {
                windows = windows.filter { $0.app.pid == pid }
            }
            if let appId = args.filteringFlags.appIdFilter {
                windows = windows.filter { $0.app.rawAppBundleId == appId }
            }
        }

        if args.outputOnlyCount {
            return .succ(io.out("\(windows.count)"))
        } else {
            var _list: [WindowWithPrefetchedTitle] = [] // todo cleanup
            for window in windows {
                guard let window = try? await WindowWithPrefetchedTitle.resolveWindow(window, for: args.format, .nonCancellable) else { return .fail(io.err(bugPrompt())) }
                _list.append(window)
            }
            _list = _list.filter { $0.window.isBound }
            _list = _list.sortedBy([{ $0.window.app.name ?? "" }, { $0.title ?? "" }])

            let list = _list.map { AeroObj.window($0) }
            if args.json {
                return switch list.formatToJson(args.format, ignoreRightPaddingVar: args._format.isEmpty) {
                    case .success(let json): .succ(io.out(json))
                    case .failure(let msg): .fail(io.err(msg))
                }
            } else {
                return switch list.format(args.format) {
                    case .success(let lines): .succ(io.out(lines))
                    case .failure(let msg): .fail(io.err(msg.map(\.description).joinErrors()))
                }
            }
        }
    }
}
