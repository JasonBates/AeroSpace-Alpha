import AppKit
import Common

/// Problem ID-B6E178F2: It's not first-class citizen command in AeroSpace model, since it interacts with macOS API directly.
/// Consecutive macos-native-fullscreen commands may not works as expected (because macOS may report correct state with a
/// delay), or may flicker
///
/// The same applies to macos-native-minimize command
struct MacosNativeFullscreenCommand: Command {
    let args: MacosNativeFullscreenCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard !serverArgs.isReadOnly else { return .fail(io.err("macos-native-fullscreen is unavailable in read-only mode")) }
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        // A timed out read isn't "not fullscreen": entering again would record the fullscreen container itself as the
        // place to return to, and the window would be stranded there when it leaves fullscreen
        let prevState: Bool
        switch try? await window.isMacosFullscreenOrTimeout(.nonCancellable) {
            case .succ(let isFullscreen): prevState = isFullscreen
            case .timeout: return .fail(io.err(appDidNotAnswerInTime("whether the window is in macOS native fullscreen")))
            case nil: return .fail(io.err(bugPrompt()))
        }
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
                        _ = try await window.relayoutWindow(on: workspace, .nonCancellable)
                    } catch {
                        return .fail(io.err(bugPrompt()))
                    }
            }
        }
        return .succ
    }
}
