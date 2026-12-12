import AppKit
import Common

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
        let answer: Bool?
        do { answer = try await window.isMacosMinimizedIfAnswered(.nonCancellable) } catch { return .fail(io.err(bugPrompt())) }
        guard let isMinimized = answer else { return .fail(io.err(appDidNotAnswer(window))) }
        let newState = !isMinimized
        window.setNativeMinimized(newState)
        if newState { // minimize
            bindToMacosMinimizedContainer(window)
            return .succ
        } else { // unminimize
            return .fail(io.err("The command is uncapable of unminimizing windows yet. Sorry")) // dead code. should never be possible, see the comment above
        }
    }
}
