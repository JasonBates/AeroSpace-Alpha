import AppKit
import Common

func appDidNotAnswerInTime(_ question: String) -> String {
    "The app didn't answer in time \(question). Nothing was changed. Try again"
}

/// See: MacosNativeFullscreenCommand. Problem ID-B6E178F2
struct MacosNativeMinimizeCommand: Command {
    let args: MacosNativeMinimizeCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard !serverArgs.isReadOnly else { return .fail(io.err("macos-native-minimize is unavailable in read-only mode")) }
        // resolveTargetOrReportError on already minimized windows will always fail
        // It would be easier if minimized windows were part of the workspace in tree hierarchy
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
        guard let window = target.windowOrNil else {
            return .fail(io.err(noWindowIsFocused))
        }
        let newState: Bool
        switch try? await window.isMacosMinimizedOrTimeout(.nonCancellable) {
            case .succ(let isMinimized): newState = !isMinimized
            // Don't minimize on a guess: the window would be parked although the app never minimized it
            case .timeout: return .fail(io.err(appDidNotAnswerInTime("whether the window is minimized")))
            case nil: return .fail(io.err(bugPrompt()))
        }
        window.setNativeMinimized(newState)
        if newState { // minimize
            bindToMacosMinimizedContainer(window)
            return .succ
        } else { // unminimize
            return .fail(io.err("The command is uncapable of unminimizing windows yet. Sorry")) // dead code. should never be possible, see the comment above
        }
    }
}
