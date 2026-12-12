import AppKit
import Common

struct ModeCommand: Command {
    let args: ModeCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = false

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        let target = args.targetMode.val
        guard config.modes[target] != nil else {
            return .fail(io.err("Mode '\(target)' doesn't exist. Available modes: \(config.modes.keys.sorted().joined(separator: ", "))"))
        }
        await activateMode_nonCancellable(target)
        return .succ
    }
}
