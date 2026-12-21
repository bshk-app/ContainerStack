import ContainerStackCore
import Darwin
import Foundation

@main
struct ContainerStackRuntime {
    static func main() async {
        redirectOutputToRuntimeLog()
        Termination.endChildrenFirst()

        // Resolved once: the same root decides both which binary runs and
        // whether the daemon is told where its plugins live. Deriving them
        // separately is how they drift apart.
        let groupsFile =
            ProcessInfo.processInfo.environment["CONTAINERSTACK_RUNTIME_GROUPS_FILE"]
            .map { URL(fileURLWithPath: $0) }
            ?? RuntimeGroupsFile.url(home: FileManager.default.homeDirectoryForCurrentUser)
        let sharedRuntimes = SharedRuntimesFlag.needed(for: RuntimeGroupsFile.read(at: groupsFile))
        print("Shared runtimes: flag \(sharedRuntimes ? "on" : "off")")
        let configuration = RuntimeProcessConfiguration.make(
            socktainerPath: socktainerPath(),
            bundledInstallRoot: RuntimeProcessConfiguration.bundledInstallRoot(
                forExecutableAt: Bundle.main.executableURL
            ),
            sharedRuntimes: sharedRuntimes
        )

        do {
            // Shared with the app, which refuses to launch this helper on the same verdict.
            let verdict = ContainerVersionCheck.run(configuration)
            if let complaint = verdict.diagnosticMessage {
                fail(complaint)
            }

            try await runRuntime(configuration)
        } catch {
            fail("\(error)")
        }
        Termination.endIfRequested()
    }

    private static func fail(_ reason: String) -> Never {
        Termination.endIfRequested()
        fputs("ContainerStackRuntime: \(reason)\n", stderr)
        exit(EXIT_FAILURE)
    }

    /// launchd gives the agent no output destination, so the helper owns its log file.
    /// Append mode keeps it safe when the app is also writing to the same file.
    ///
    /// `CONTAINERSTACK_RUNTIME_LOG` is for tests that run the helper: the default log is the
    /// user's, and the helper ignores `HOME`.
    private static func redirectOutputToRuntimeLog() {
        let candidates =
            ProcessInfo.processInfo.environment["CONTAINERSTACK_RUNTIME_LOG"].map { [URL(fileURLWithPath: $0)] }
            ?? RuntimePaths.runtimeLogCandidates(
                home: FileManager.default.homeDirectoryForCurrentUser,
                temporaryDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
            )

        var rejected: [String] = []
        for candidate in candidates {
            if let failure = redirectOutput(to: candidate) {
                rejected.append(failure)
                continue
            }

            print("--- ContainerStackRuntime started \(Date().formatted(.iso8601)) ---")
            // Said into the sink that opened, not the one that did not: launchd gives the agent no
            // stderr, so a reason reported before the redirect is a reason nobody can read.
            for failure in rejected {
                print("ContainerStackRuntime: \(failure)")
            }
            return
        }

        for failure in rejected {
            fputs("ContainerStackRuntime: \(failure)\n", stderr)
        }
        fputs("ContainerStackRuntime: no writable log destination, running unredirected\n", stderr)
    }

    /// `nil` once stdout and stderr point at `url`, otherwise why they do not.
    private static func redirectOutput(to url: URL) -> String? {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return "cannot create \(directory.path): \(error)"
        }

        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard descriptor >= 0 else {
            return "cannot open \(url.path): \(String(cString: strerror(errno)))"
        }
        defer { close(descriptor) }

        // A failed dup2 leaves the descriptor open but the stream unredirected, which is the same
        // blindness this function exists to prevent — so it fails the candidate rather than lying.
        guard dup2(descriptor, STDOUT_FILENO) >= 0, dup2(descriptor, STDERR_FILENO) >= 0 else {
            return "cannot redirect output to \(url.path): \(String(cString: strerror(errno)))"
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        return nil
    }

    private static func socktainerPath() -> String {
        if let override = ProcessInfo.processInfo.environment["CONTAINERSTACK_SOCKTAINER_PATH"] {
            return override
        }

        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            return executable.deletingLastPathComponent().appending(path: "socktainer").path
        }

        return RuntimePaths.sibling(
            named: "socktainer",
            ofExecutableAt: CommandLine.arguments[0],
            workingDirectory: FileManager.default.currentDirectoryPath
        )
    }

    /// Bounded: this backs the `--version` pin and the `system status` poll inside
    /// `waitForContainerSystem`. Unbounded, a wedged apiserver blocked here *before* that
    /// 30-attempt loop could ever apply its own limit, and launchd's `SuccessfulExit=false`
    /// does not restart a merely-hung process — so the helper stayed wedged for good.
    private static func output(executablePath: String, arguments: [String]) throws -> String {
        let result = try ProcessRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            output: .capture(includingStandardError: true),
            timeout: ProcessRunner.diagnosticTimeout
        )

        guard result.status == 0 else {
            throw RuntimeProcessError.failed(
                executablePath: executablePath,
                status: result.status
            )
        }

        return result.output
    }

    /// Apple Container may already be up and another ContainerStack instance may already own the
    /// Docker socket. Starting a second bridge in that case fails and leaves the app reporting a
    /// dead runtime while the socket is perfectly healthy, so adopt what is already running.
    private static func runRuntime(_ configuration: RuntimeProcessConfiguration) async throws {
        // system start writes the launchd plist even when an older server is still running.
        if configuration.containerInstallRoot != nil,
            let status = try? output(executablePath: configuration.containerPath, arguments: ["system", "status"]),
            let conflict = configuration.bundledRuntimeConflict(status: status)
        {
            throw RuntimeProcessError.wrongRuntime(conflict)
        }
        try run(
            executablePath: configuration.containerPath,
            arguments: configuration.containerStartArguments,
            timeout: ProcessRunner.lifecycleTimeout
        )
        try waitForContainerSystem(configuration)
        try terminateLegacyBundledSocktainer(configuration: configuration)

        let decision = RuntimeStartupPlanner.decide(
            socketFileExists: FileManager.default.fileExists(atPath: configuration.socketPath),
            bridgeResponds: await bridgeResponds(socketPath: configuration.socketPath),
            bridgeIsOurs: ourBridgeHoldsSocket(
                executablePath: configuration.socktainerPath,
                socketPath: configuration.socketPath
            )
        )

        switch decision {
        case .bridgeAlreadyRunning:
            print("Docker bridge already listening on \(configuration.socketPath); adopting it.")
            // The helper that started this bridge is gone, so nothing else stops its idle builders.
            // Ends with the bridge process, as a supervising helper does: the app reads a live
            // helper and a dead socket as a runtime that is still starting.
            await watchBuilders(untilExitOf: adoptedBridge(socketPath: configuration.socketPath), configuration)
        case .foreignBridge:
            // Refuse rather than adopt, and refuse rather than kill: a socktainer
            // someone runs on purpose is theirs. Naming the remedy is the part
            // that was missing - the socket answers, so nothing else reports it.
            print(
                """
                Docker bridge on \(configuration.socketPath) is not the one this build ships \
                (\(configuration.socktainerPath) is not running). Lifecycle calls may hang. \
                Stop the other bridge, then start the runtime again.
                """
            )
        case .removeStaleSocket:
            let sweep = startSharedContainerSweep(socketPath: configuration.socketPath)
            defer { sweep.cancel() }
            try? FileManager.default.removeItem(atPath: configuration.socketPath)
            print("Removed stale socket \(configuration.socketPath).")
            startBuilderIdleMonitor(socketPath: configuration.socketPath)
            // Supervised, so deliberately unbounded — see `run(…timeout:)`.
            try run(
                executablePath: configuration.socktainerPath,
                arguments: configuration.socktainerArguments,
                environment: RuntimeProcessConfiguration.socktainerEnvironment(),
                timeout: nil
            )
        case .startBridge:
            let sweep = startSharedContainerSweep(socketPath: configuration.socketPath)
            defer { sweep.cancel() }
            startBuilderIdleMonitor(socketPath: configuration.socketPath)
            try run(
                executablePath: configuration.socktainerPath,
                arguments: configuration.socktainerArguments,
                environment: RuntimeProcessConfiguration.socktainerEnvironment(),
                timeout: nil
            )
        }
    }

    /// Stops a builder after it is idle for the time set in Settings. A builder VM keeps the memory
    /// it has used until it stops, and nothing else stops it. Detached, because the supervising
    /// `run` blocks this thread until socktainer exits.
    @discardableResult
    private static func startBuilderIdleMonitor(socketPath: String) -> Task<Void, Never> {
        Task.detached {
            await BuilderIdleMonitor.watch(client: DockerAPIClient(socketPath: socketPath)) { id, limit in
                let minutes = (limit?.components.seconds ?? 0) / 60
                print("Stopped the builder \(id): it did no work for \(minutes) minutes.")
            }
        }
    }

    private static func startSharedContainerSweep(socketPath: String) -> Task<Void, Never> {
        Task.detached {
            let client = DockerAPIClient(
                socketPath: socketPath, retryPolicy: DockerRetryPolicy(maxAttempts: 1, delay: .zero))
            await SharedContainerSweep.waitAndRun(client: client, socketPath: socketPath) { print($0) }
        }
    }

    private static func watchBuilders(untilExitOf bridge: pid_t?, _ configuration: RuntimeProcessConfiguration) async {

        guard let bridge else { return }
        let sweep = startSharedContainerSweep(socketPath: configuration.socketPath)
        defer { sweep.cancel() }
        let monitor = startBuilderIdleMonitor(socketPath: configuration.socketPath)
        await ProcessExit.wait(for: bridge)
        monitor.cancel()
        print("Adopted Docker bridge (pid \(bridge)) exited.")
    }

    private static func adoptedBridge(socketPath: String) -> pid_t? {
        BridgeOwnership.holder(lsofOutput: capture("/usr/sbin/lsof", ["-Fpcn", "--", socketPath]))
    }

    private static func terminateLegacyBundledSocktainer(
        configuration: RuntimeProcessConfiguration
    ) throws {
        try LegacySocktainerRetirement.retire(
            executablePath: configuration.socktainerPath,
            maxChecks: 20,
            processListing: processListing,
            signal: signalTerm,
            wait: { usleep(100_000) }
        )
    }

    private static func processListing() throws -> String {
        let result = try ProcessRunner.run(
            executablePath: "/bin/ps",
            arguments: ["-A", "-ww", "-o", "pid=,command="],
            output: .capture(includingStandardError: true),
            timeout: ProcessRunner.diagnosticTimeout
        )

        guard result.status == 0 else {
            throw RuntimeProcessError.failed(executablePath: "/bin/ps", status: result.status)
        }

        return result.output
    }

    private static func signalTerm(pid: Int32) throws -> LegacySocktainerSignalResult {
        if kill(pid, SIGTERM) == 0 {
            return .delivered
        }

        let signalErrno = errno
        if signalErrno == ESRCH {
            return .alreadyExited
        }
        throw RuntimeProcessError.signalFailed(pid: pid, errno: signalErrno)
    }

    /// Whether the bridge this build ships is the process holding the socket.
    /// Asked of `lsof` and the process table rather than over the socket: the API
    /// is Docker's, so every socktainer answers it identically and no reply
    /// distinguishes builds.
    private static func ourBridgeHoldsSocket(
        executablePath: String,
        socketPath: String
    ) -> Bool {
        BridgeOwnership.isOurs(
            holder: BridgeOwnership.holder(
                lsofOutput: capture("/usr/sbin/lsof", ["-Fpcn", "--", socketPath])
            ),
            ourPIDs: ProcessTable.pids(
                forExecutable: executablePath,
                in: capture("/bin/ps", ["-A", "-o", "pid=,command="])
            )
        )
    }

    private static func capture(_ executablePath: String, _ arguments: [String]) -> String {
        let result = try? ProcessRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            output: .capture(includingStandardError: false),
            timeout: ProcessRunner.diagnosticTimeout
        )
        return result?.output ?? ""
    }

    private static func bridgeResponds(socketPath: String) async -> Bool {
        let client = DockerAPIClient(
            socketPath: socketPath,
            retryPolicy: DockerRetryPolicy(maxAttempts: 1, delay: .zero)
        )
        return (try? await client.ping()) ?? false
    }

    private static func waitForContainerSystem(_ configuration: RuntimeProcessConfiguration) throws {
        let executablePath = configuration.containerPath
        var lastStatus = ""
        for _ in 0..<30 {
            if let status = try? output(
                executablePath: executablePath,
                arguments: ["system", "status"]
            ) {
                lastStatus = status
                if let conflict = configuration.bundledRuntimeConflict(status: status) {
                    throw RuntimeProcessError.wrongRuntime(conflict)
                }
                if RuntimeStatusParser.isRunning(status) {
                    return
                }
            }
            sleep(1)
        }
        throw RuntimeProcessError.notReady(
            executablePath: executablePath,
            statusOutput: lastStatus
        )
    }

    /// `timeout` is explicit at every call site because the two uses are opposites:
    /// `container system start` must be bounded, while `socktainer` is the process this helper
    /// exists to supervise — it is expected to run until the helper itself is told to stop, and
    /// a deadline there would kill the Docker bridge on a timer.
    private static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: Duration?
    ) throws {
        let result = try ProcessRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            output: .inherit,
            environment: environment,
            timeout: timeout
        )

        guard result.status == 0 else {
            throw RuntimeProcessError.failed(
                executablePath: executablePath,
                status: result.status
            )
        }
    }
}

enum RuntimeProcessError: Error, CustomStringConvertible {
    case failed(executablePath: String, status: Int32)
    case wrongRuntime(String)
    case signalFailed(pid: Int32, errno: Int32)
    case notReady(executablePath: String, statusOutput: String)

    var description: String {
        switch self {
        case .wrongRuntime(let message): message
        case .failed(let executablePath, let status):
            "\(executablePath) exited with status \(status)"
        case .signalFailed(let pid, let errno):
            "failed to signal pid \(pid): errno \(errno)"
        case .notReady(let executablePath, let statusOutput):
            "\(executablePath) did not report a running API server. Last status: \(statusOutput)"
        }
    }
}
