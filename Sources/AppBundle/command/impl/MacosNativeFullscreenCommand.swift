import AppKit
import Common

/// Problem ID-B6E178F2: It's not first-class citizen command in AeroSpace model, since it interacts with macOS API directly.
/// Consecutive macos-native-fullscreen commands may not works as expected (because macOS may report correct state with a
/// delay), or may flicker
///
/// The same applies to macos-native-minimize command
func appDidNotAnswer(_ window: Window) -> String {
    "'\(window.app.name ?? "The app")' didn't answer in time, so the state of its window is unknown. Nothing was changed. Try again"
}

struct MacosNativeFullscreenCommand: Command {
    let args: MacosNativeFullscreenCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard !serverArgs.isReadOnly else { return .fail(io.err("macos-native-fullscreen is unavailable in read-only mode")) }
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        let answer: Bool?
        do { answer = try await window.isMacosFullscreenIfAnswered(.nonCancellable) } catch { return .fail(io.err(bugPrompt())) }
        // A guess of "not fullscreen" would file an already fullscreen window as fullscreen a second time,
        // with the fullscreen container as the place to return to: the window never comes back to its tile
        guard let prevState = answer else { return .fail(io.err(appDidNotAnswer(window))) }
        let newState: Bool = switch args.toggle {
            case .on: true
            case .off: false
            case .toggle: !prevState
        }
        if newState == prevState {
            return switch args.failIfNoop {
                case true: .fail
                case false:
                    .succ(io.err((newState ? "Already fullscreen. " : "Already not fullscreen. ") +
                            "Tip: use --fail-if-noop to exit with non-zero exit code"))
            }
        }
        window.setNativeFullscreen(newState)
        guard let workspace = window.visualWorkspace else {
            return .fail(io.err(windowIsntPartOfTree(window)))
        }
        if newState { // Enter fullscreen
            enterMacOsNativeFullscreen(window: window, workspace: workspace)
        } else { // Exit fullscreen
            switch window.layoutReason {
                case .macos(let prevParentKind):
                    do {
                        try await exitMacOsNativeUnconventionalState(
                            window: window,
                            prevParentKind: prevParentKind,
                            workspace: workspace,
                            .nonCancellable,
                        )
                    } catch {
                        return .fail(io.err(bugPrompt()))
                    }
                default:
                    do {
                        try await window.relayoutWindow(on: workspace, .nonCancellable)
                    } catch {
                        return .fail(io.err(bugPrompt()))
                    }
            }
        }
        return .succ
    }
}
