import ContainerStackCore
import Foundation

@MainActor
extension RuntimeViewModel {
    /// Restarts the bridge when the one serving is not the one this bundle ships.
    ///
    /// The bridge runs under a LaunchAgent, so replacing the app — an update, or a developer
    /// restaging a build — leaves the old process alive from the old executable image, under an
    /// unchanged path. Nothing looks wrong, and the app keeps driving a bridge whose code it no longer
    /// contains: during this feature's own development that silently invalidated two rounds of live
    /// verification.
    ///
    /// Attempted at most once per launch. A restart that keeps failing must not become a loop, and the
    /// identity is recorded only on success, so a failure is visible in the sidebar rather than
    /// papered over.
    /// From the probe, whose restart is a request the queue may drop while a Start runs.
    func adoptBridgeIfStale(observed: Int) async {
        await adoptBridgeIfStale(restart: {
            await self.run(.restart(replacingSibling: false), origin: .staleBridge, observed: observed)
        })
    }

    /// From inside Start, which restarts under its own token: a request from inside an operation
    /// would be dropped or wait on itself (#102).
    func adoptBridgeIfStale(during token: Int) async {
        await adoptBridgeIfStale(
            canCheck: { self.lifecycle.isCurrent(token) },
            restart: {
                let restarted = await self.performRestart(replacingSibling: false, token: token)
                return self.lifecycle.isCurrent(token) ? .completed(restarted) : .superseded
            })
    }

    private func adoptBridgeIfStale(
        canCheck: () -> Bool = { true },
        restart: () async -> RuntimeOperationOutcome
    ) async {
        guard !(await deferBundledUpdate(runtimeConfiguration(), adoptingBridge: true)), canCheck() else { return }
        await adoptBridgeIfStale(
            loadRecorded: { RuntimeHelperIdentityStore().load() },
            loadCurrent: { self.bundledBridgeIdentity() },
            canCheck: canCheck,
            restart: restart,
            recordIdentity: { self.recordBridgeIdentity() },
            foreignBridge: { await self.currentForeignBridge() }
        )
    }

    /// Switching a running daemon interrupts workloads and may delete disposable containers.
    func deferBundledUpdate(_ configuration: RuntimeProcessConfiguration, adoptingBridge: Bool = false) async -> Bool {
        guard configuration.containerInstallRoot != nil else { return false }
        let observed = (lifecycle.generation, lifecycle.latest)
        let status = await steps.systemStatus(configuration.containerPath)
        guard observed == (lifecycle.generation, lifecycle.latest), !Task.isCancelled else { return true }
        if adoptingBridge && !RuntimeStatusParser.isRunning(status) {
            runtimeUpdateMessage =
                "Could not verify the running server. Save your work before restarting. "
                + "Restarting stops containers and removes those created with --rm."
            return true
        }
        runtimeUpdateMessage = configuration.bundledRuntimeConflict(status: status)
        return runtimeUpdateMessage != nil
    }

    func adoptBridgeIfStale(
        loadRecorded: () -> RuntimeHelperIdentity?,
        loadCurrent: () -> RuntimeHelperIdentity?,
        canCheck: () -> Bool = { true },
        restart: () async -> RuntimeOperationOutcome,
        recordIdentity: () -> Void,
        foreignBridge: () async -> ForeignBridge? = { nil }
    ) async {
        while bridgeIdentityCheckWaiters != nil {
            await withCheckedContinuation { bridgeIdentityCheckWaiters?.append($0) }
        }
        guard !hasCheckedBridgeIdentity, canCheck(), runtimeState.isHealthy else { return }
        bridgeIdentityCheckWaiters = []
        defer {
            let waiters = bridgeIdentityCheckWaiters ?? []
            bridgeIdentityCheckWaiters = nil
            for waiter in waiters { waiter.resume() }
        }
        if await checkBridgeIdentity(
            recorded: loadRecorded(),
            current: loadCurrent(),
            restart: restart,
            recordIdentity: recordIdentity,
            foreignBridge: foreignBridge
        ) {
            hasCheckedBridgeIdentity = true
        }
    }

    func adoptBridgeIfStale(
        recorded: RuntimeHelperIdentity?,
        current: RuntimeHelperIdentity?,
        restart: () async -> RuntimeOperationOutcome,
        recordIdentity: () -> Void,
        foreignBridge: () async -> ForeignBridge? = { nil }
    ) async {
        await adoptBridgeIfStale(
            loadRecorded: { recorded }, loadCurrent: { current }, restart: restart,
            recordIdentity: recordIdentity, foreignBridge: foreignBridge
        )
    }

    private func checkBridgeIdentity(
        recorded: RuntimeHelperIdentity?,
        current: RuntimeHelperIdentity?,
        restart: () async -> RuntimeOperationOutcome,
        recordIdentity: () -> Void,
        foreignBridge: () async -> ForeignBridge?
    ) async -> Bool {
        // Ownership first, and independent of build staleness. `needsRestart` is
        // `recorded != current`, and the app records its own helper whenever it
        // launches one - so on a stable build the identities match and this
        // routine would return before ever asking who is actually serving. That
        // is the reported case: a foreign bridge takes the socket, every check
        // passes, and lifecycle calls hang with nothing to look at.
        let observedLifecycle = (lifecycle.generation, lifecycle.latest)
        let initialOwner = await foreignBridge()
        guard observedLifecycle == (lifecycle.generation, lifecycle.latest), runtimeState.isHealthy else {
            return false
        }
        if let foreign = initialOwner {
            serviceMessage = Self.foreignBridgeMessage(foreign)
            return true
        }

        guard
            RuntimeStaleness.needsRestart(
                isServing: true,
                recorded: recorded,
                current: current
            )
        else {
            return true
        }

        let progressMessage =
            "Restarting the runtime: the running bridge is from an older build."
        serviceMessage = progressMessage
        let outcome = await restart()
        if serviceMessage == progressMessage {
            serviceMessage = nil
        }
        // A dropped or superseded restart leaves the check available to the next caller.
        guard case .completed(let restarted) = outcome else { return false }
        guard restarted else { return true }

        // A restart stops only the bridge this build ships, deliberately - a
        // socktainer someone runs from elsewhere is theirs. So a restart can
        // "succeed" while a foreign bridge has taken the socket in the meantime,
        // and recording our identity there would declare the mismatch resolved.
        let restartedLifecycle = (lifecycle.generation, lifecycle.latest)
        let currentOwner = await foreignBridge()
        guard restartedLifecycle == (lifecycle.generation, lifecycle.latest) else { return false }
        if let foreign = currentOwner {
            serviceMessage = Self.foreignBridgeMessage(foreign)
            return true
        }

        recordIdentity()
        if !Task.isCancelled, serviceMessage == nil {
            serviceMessage = "Runtime restarted on the current build."
        }
        return true
    }

    /// The banner owns this wording; the launch-time discovery reuses it so the
    /// two cannot drift apart.
    static func foreignBridgeMessage(_ bridge: ForeignBridge) -> String {
        RuntimeState.foreignBridge(bridge).detail ?? ""
    }

    /// Who holds the socket when it is not the bridge this bundle ships, named so the banner
    /// can say which process it is and whether a restart replaces it (F-014).
    /// The Docker API cannot answer this - every socktainer replies the same - and
    /// neither can "is our binary running", since the bridge takes a `--socket`
    /// argument and ours may be serving a different path.
    func currentForeignBridge() async -> ForeignBridge? {
        let socketPath = socketPath
        let bridgePath = RuntimeLaunchPlan(appBundleURL: Bundle.main.bundleURL).bridgePath
        return await ProcessRunner.offCooperativePool {
            guard FileManager.default.fileExists(atPath: socketPath) else {
                return ForeignBridge(socketPath: socketPath)
            }
            let output = RuntimeShell.output(executablePath: "/usr/sbin/lsof", arguments: ["-Fpcn", "--", socketPath])
            guard let holder = BridgeOwnership.holder(lsofOutput: output) else {
                return ForeignBridge(socketPath: socketPath)
            }
            return BridgeOwnership.foreignBridge(
                socketPath: socketPath,
                holder: holder,
                ourBridgePath: bridgePath,
                listing: RuntimeShell.output(executablePath: "/bin/ps", arguments: ["-A", "-o", "pid=,command="])
            )
        }
    }

    /// Records the bridge this app just launched, so a later launch can tell it apart from one it
    /// knows nothing about. Called where the app starts the helper itself — without it the cold-start
    /// path leaves no record, and the *next* launch would restart a perfectly current bridge and tell
    /// the user it was the wrong build.
    func recordBridgeIdentity() {
        guard let identity = bundledBridgeIdentity() else { return }
        do {
            try RuntimeHelperIdentityStore().save(identity)
            // Nothing to say when it worked: the interesting case is the failure below.
        } catch {
            serviceMessage = "Runtime started, but its identity could not be recorded: \(error)"
        }
    }

    private func bundledBridgeIdentity() -> RuntimeHelperIdentity? {
        let plan = RuntimeLaunchPlan(appBundleURL: Bundle.main.bundleURL)
        return RuntimeHelperIdentity.read(
            helperURL: URL(fileURLWithPath: plan.bridgePath),
            bundleVersion: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        )
    }
}
