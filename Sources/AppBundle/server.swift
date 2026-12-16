import AppKit
import Common
import Network

func startUnixSocketServer() {
    try? FileManager.default.removeItem(atPath: socketPath)
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .unix(path: socketPath)
    let listener = Result { try NWListener(using: params) }.getOrDie()
    listener.newConnectionHandler = { connection in
        Task.startUnstructured {
            defer { connection.cancel() }
            connection.start(queue: .global())
            await newConnection(connection)
        }
    }
    listener.start(queue: .global())
}

func toggleReleaseServerIfDebug(_ state: EnableCmdArgs.State) async {
    if serverArgs.isReadOnly { return }
    if !isDebug { return }
    let socketFile = "/tmp/\(stableAeroSpaceAppId)-\(unixUserName).sock"
    let connection = NWConnection(to: NWEndpoint.unix(path: socketFile), using: .tcp)
    defer { connection.cancel() }
    if await connection.initConnection().error != nil { // Can't connect, AeroSpace.app is not running
        return
    }

    let req = ClientRequest(args: ["enable", state.rawValue], stdin: "", windowId: nil, workspace: nil)
    _ = await connection.writeAtomic(req)
    _ = await connection.readNonAtomic()
}

private let serverVersionAndHash = "\(aeroSpaceAppVersion) \(gitHash)"

private func newConnection(_ connection: NWConnection) async { // todo add exit codes
    func answerToClient(exitCode: Int32, stdout: String = "", stderr: String = "") async {
        let ans = ServerAnswer(exitCode: exitCode, stdout: stdout, stderr: stderr, serverVersionAndHash: serverVersionAndHash)
        await answerToClient(ans)
    }
    func answerToClient(_ ans: ServerAnswer) async {
        _ = await connection.writeAtomic(ans)
    }

    guard let clientVersion = await connection.readUInt32().getIgnoringErrorsOrNil() else { return }
    // The server unconditionally answers with the only version it supports
    if await connection.writeUInt32(SOCKET_PROTOCOL_VERSION).error != nil { return }
    if clientVersion != SOCKET_PROTOCOL_VERSION { return }

    while true {
        guard let rawRequest = await connection.readNonAtomic().getOrNil(onFailure: { err in
            await answerToClient(exitCode: EXIT_CODE_TWO, stderr: "Error: \(err)")
        }) else { return }
        guard let request = await ClientRequest.decodeJson(rawRequest).getOrNil(onFailure: { err in
            let msg = """
                Can't parse request \(String(describing: String(data: rawRequest, encoding: .utf8)).singleQuoted).
                Error: \(err)
                """
            return await answerToClient(exitCode: EXIT_CODE_TWO, stderr: msg)
        }) else { continue }
        // Handle subscribe before parseCommand (subscribe doesn't have a Command impl)
        if request.args.first == "subscribe" {
            switch parseSubscribeCmdArgs(request.args.slice(1...).orDie()) {
                case .cmd(let subscribeArgs): await handleSubscribeAndWaitTillError(connection, subscribeArgs)
                case .help(let help): await answerToClient(exitCode: EXIT_CODE_ZERO, stdout: help)
                case .failure(let err): await answerToClient(exitCode: err.exitCode, stderr: err.msg)
            }
            continue
        }
        let parsedCmd = parseCommand(request.args)
        guard let token: RunSessionGuard = await .isServerEnabled(orIsEnableCommand: parsedCmd.cmdOrNil) else {
            await answerToClient(
                exitCode: EXIT_CODE_TWO,
                stderr: "\(aeroSpaceAppName) server is disabled and doesn't accept commands. " +
                    "You can use 'aerospace enable on' to enable the server",
            )
            continue
        }
        switch parsedCmd {
            case .help(let help):
                await answerToClient(exitCode: EXIT_CODE_ZERO, stdout: help)
                continue
            case .failure(let err):
                await answerToClient(exitCode: err.exitCode, stderr: err.msg)
                continue
            case .cmd(let command):
                var answer: ServerAnswer =
                    await Result {
                        try await runSocketCommand(command, request, token)
                    }
                    .get { err in
                        ServerAnswer(
                            exitCode: command.args.failExitCode,
                            stderr: "Fail to await main thread. \(err.localizedDescription)",
                            serverVersionAndHash: serverVersionAndHash,
                        )
                    }
                if request.windowId == nil || request.workspace == nil {
                    answer.stderr += "\n\nAeroSpace client has sent incomplete JSON request. 'windowId' or/and 'workspace' fields are missing. Please forward your AEROSPACE_WINDOW_ID and AEROSPACE_WORKSPACE environment variables to these JSON fields. If the appropriate environment variables are empty, pass explicit 'null' in the JSON."
                }
                await answerToClient(answer)
                continue
        }
    }
}

@MainActor
func runSocketCommand(_ command: any Command, _ request: ClientRequest, _ token: RunSessionGuard) async throws -> ServerAnswer {
    let env = CmdEnv(
        windowId: request.windowId.flattenOptional(),
        workspaceName: request.workspace.flattenOptional(),
    )
    // A focus notification can replace the refresh that a bulk report is
    // waiting for. Give that replacement one turn without cancelling it.
    // Bound the wait so a stream of events cannot starve the client.
    let workspaceReport = (command as? ListWorkspacesCommand)?.args.filteringFlags.onMonitors == [.all]
    let windowReport = (command as? ListWindowsCommand)?.canReadSettledModel == true
    let report = workspaceReport || windowReport
    if report, let active = desktopSessions.active {
        await active.value
        try Task.checkCancellation()
        if active.isCancelled, let replacement = desktopSessions.active {
            await replacement.value
            try Task.checkCancellation()
        }
    }
    let result: CmdResult
    // Local diagnostics do not mutate the desktop. Even Shell.run would refresh the
    // model and invoke focus callbacks, perturbing the measurement.
    if let debug = command as? DebugWindowsCommand, debug.args.health || debug.args.trace != nil {
        let io = CmdIoImpl(stdin: .init(request.stdin))
        let code = await debug.run(env, io)
        result = CmdResult(stdout: io.stdout, stderr: io.stderr, exitCode: Int32ExitCode(rawValue: code.rawValue))
    } else if report, desktopSessions.isIdle {
        // ListWindowsCommand is async even without titles. Reserve the desktop
        // across any suspension, without dispatching callbacks or requesting layout.
        result = try await desktopSessions.runInteractive {
            if case .requiresEnabled = token, !TrayMenuModel.shared.isEnabled { throw CancellationError() }
            let io = CmdIoImpl(stdin: .init(request.stdin))
            let code = await command.run(env, io)
            return CmdResult(stdout: io.stdout, stderr: io.stderr, exitCode: Int32ExitCode(rawValue: code.rawValue))
        }
    } else {
        result = try await runLightSession(.socketServer(command.args), token) {
            await command.run(env, CmdStdin(request.stdin))
        }
    }
    return ServerAnswer(
        exitCode: result.exitCode.rawValue,
        stdout: result.stdout.joined(separator: "\n"),
        stderr: result.stderr.joined(separator: "\n"),
        serverVersionAndHash: serverVersionAndHash,
    )
}
