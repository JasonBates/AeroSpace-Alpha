import Foundation
import Common

struct ResizeCommand: Command {
    let args: ResizeCmdArgs
    /*conforms*/ let shouldResetClosedWindowsCache = true

    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }

        let amount: ResizeAmount = switch args.units.val {
            case .set(let unit): .absolute(CGFloat(unit))
            case .add(let unit): .change(CGFloat(unit))
            case .subtract(let unit): .change(-CGFloat(unit))
        }
        let request = ResizeRequest(dimension: args.dimension.val, amount: amount, independent: args.independent)
        if let window = target.windowOrNil {
            switch request.apply(to: window) {
                case .resized: return .succ
                case .rejected: return .fail
                case .floating: return await resizeFloating(window, target.workspace, request, io)
                case .noTarget: break
            }
        }
        return .fail(io.err("The window isn't inside a tiles container that can be resized"))
    }

    @MainActor
    private func resizeFloating(_ window: Window, _ workspace: Workspace, _ request: ResizeRequest, _ io: CmdIo) async -> BinaryExitCode {
        let generation = window.nativeGeometryGeneration
        let parent = window.parent
        guard let rect = try? await window.getAxRect(.nonCancellable), rect.width > 0, rect.height > 0 else {
            return .fail(io.err("Can't read the window's frame"))
        }
        guard window.nativeGeometryGeneration == generation, window.lifeStatus == .alive,
              window.isFloating, window.parent === parent, window.nodeWorkspace === workspace
        else { return .fail(io.err("The window changed while reading its frame")) }
        let frame = request.floatingBounds(rect, within: workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps)
        // A window on a hidden workspace is parked in a screen corner. Change only its size so it stays hidden
        window.setAxFrame(workspace.isVisible ? frame.topLeftCorner : nil, frame.size, reason: .resize)
        return .succ
    }
}
