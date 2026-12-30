import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardAppHandoffTests {
    private static let rows = """
        [{"Id":"worker","Names":["/worker"],"State":"running"},
         {"Id":"second","Names":["/second"],"State":"running"}]
        """
    private let rootStatus = "status running\npaths.appRoot /fixture/runtime"

    @Test func appStatusIsAcceptedBeforeColdSamplingUsesVMIdentities() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let gate = StepGates()
        let model = makeModel(clock: clock, transport: transport, gate: gate)
        await transport.setContainerReplies([Self.rows])
        await model.refreshContainers()

        let output = await model.systemStatusOutput()
        #expect(await model.dashboardRootReader.latest?.read.output == output)
        await clock.advance(1)
        await gate.hold("scan")
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task { await gate.release("scan") }
        }
        await gate.waitUntilEntered("scan")
        await awaitDashboardValue { model.dashboardMetrics.hasCurrentBuilders }
        #expect(await transport.inspectCount == 0)
        #expect(await transport.statsCount == 0)

        await gate.release("scan")
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.sizes.count == 2 }
        await awaitDashboardValue { metrics.round?.measurements.values.filter { $0.stats != nil }.count == 2 }
        #expect(metrics.targets.allSatisfy { $0.startIdentity != nil })
        #expect(await transport.inspectCount == 2)
        #expect(await transport.statsCount == 2)

        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        #expect(await transport.inspectCount == 2)
        #expect(await transport.statsCount == 4)
    }

    @Test func failedContainerListKeepsRowsSizesAndBaselinesUntilTheNextSuccess() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport, gate: StepGates())
        await transport.setContainerReplies([Self.rows, "invalid response", Self.rows])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.sizes.count == 2 && metrics.round?.measurements.count == 2 }
        let priorSizes = metrics.sizes
        let priorTargets = metrics.targets
        let priorRows = metrics.presentation(runtime: .running).running.map(\.id)
        await model.refreshContainers()
        #expect(model.containersErrorMessage != nil)
        #expect(metrics.sizes == priorSizes)
        #expect(metrics.targets == priorTargets)
        #expect(metrics.presentation(runtime: .running).running.map(\.id) == priorRows)
        await model.refreshContainers()
        #expect(model.containersErrorMessage == nil)
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue {
            metrics.round?.measurements.values.first?.stats?.memoryUsage != nil
                && (metrics.round?.history.count ?? 0) >= 2
        }
        #expect(metrics.round?.cpuIsComplete == true)
        #expect(await transport.inspectCount == 2)
    }

    @Test func olderContainerFailureCannotChangeNewerSuccess() async {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport, gate: StepGates())
        await transport.setContainerReplies(["invalid response", Self.rows])
        await transport.gates.hold("containers-1")
        let old = Task { await model.refreshContainers() }
        await transport.gates.waitUntilEntered("containers-1")
        await model.refreshContainers()
        await transport.gates.release("containers-1")
        await old.value
        #expect(model.containersErrorMessage == nil)
        #expect(model.dashboardInventory.containers?.map(\.id) == ["worker", "second"])
    }

    @Test(arguments: [false, true])
    func earlierStackReloadCannotReplaceACompletedReload(cancel: Bool) async {
        let model = RuntimeViewModel(startsRuntime: false)
        let reads = StepGates()
        let stack = ComposeStack(name: "demo", fileURL: URL(fileURLWithPath: "/fixture/compose.yaml"))
        let status = ComposeServiceStatus(
            name: "worker", state: "running", health: nil, publishedPorts: [], isRunning: true)
        model.stacks = [stack]
        await reads.hold("old")
        let old = Task {
            await model.refreshStacks(
                readConfig: { _ in throw ComposeRunner.RunnerError.commandFailed("old config") },
                readStatus: { _ in
                    await reads.pass("old")
                    throw ComposeRunner.RunnerError.commandFailed("old status")
                })
        }
        await reads.waitUntilEntered("old")
        if cancel { old.cancel() }
        await model.refreshStacks(readConfig: { _ in nil }, readStatus: { _ in [status] })
        await reads.release("old")
        await old.value
        #expect(model.stackStatuses[stack.id] == [status])
        #expect(model.stackMessage == nil)
    }

    @Test(arguments: [false, true])
    func discoveredStackReloadWaitsForPublishedContainers(restart: Bool) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport, gate: StepGates())
        await transport.setContainerReplies([
            """
            [{"Id":"worker","Names":["/worker"],"State":"running","Labels":{
              "com.docker.compose.project":"demo",
              "com.docker.compose.project.config_files":"/fixture/compose.yaml"}}]
            """
        ])
        model.applyState(socketResponds: false)
        model.steps.systemStatus = { _ in "" }
        let status = ComposeServiceStatus(
            name: "worker", state: "running", health: nil, publishedPorts: [], isRunning: true)
        let revision = model.stackRefreshRevision
        let observation = Task {
            await awaitDashboardValue { model.stackRefreshRevision != revision }
            guard !Task.isCancelled else { return }
            await model.refreshStacks(readConfig: { _ in nil }, readStatus: { _ in [status] })
        }
        await transport.gates.hold("containers-1")
        let recovery = Task {
            if restart {
                let operation = RuntimeOperation.restart(replacingSibling: false)
                #expect(await model.run(operation, origin: .user) == .completed(true))
            } else {
                await model.probeRuntime()
            }
        }
        await transport.gates.waitUntilEntered("containers-1")
        #expect(model.stacks.isEmpty)
        #expect(model.allStacks.isEmpty)
        #expect(model.stackRefreshRevision == revision)
        if model.stackRefreshRevision != revision { await observation.value }
        await transport.gates.release("containers-1")
        await recovery.value
        if model.stackRefreshRevision == revision { observation.cancel() }
        await observation.value
        let stack = try #require(model.allStacks.first)
        #expect(stack.name == "demo")
        #expect(model.stackStatuses[stack.id] == [status])
    }

    @Test func launchKeepsFirstCPUBaselineWhenLifecycleCompletes() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport, gate: StepGates())
        model.applyState(socketResponds: false)
        let root = FileManager.default.temporaryDirectory
        let reads = StepGates()
        model.steps.systemStatus = { _ in
            await reads.pass("status-\(model.lifecycle.generation)")
            return "status running\npaths.appRoot \(root.path)"
        }
        defer {
            model.steps.systemStatus = { _ in "" }
            model.setResourceDashboardVisible(false)
        }
        await transport.setContainerReplies([Self.rows, Self.rows])
        await transport.gates.hold("networks")
        let turn = model.admit(.start, origin: .launch)
        let launchGeneration = model.lifecycle.generation
        let launch = Task { await model.execute(.start, turn) }
        await transport.gates.waitUntilEntered("networks")
        #expect(model.runtimeState == .running)
        let first = clock.now
        model.setResourceDashboardVisible(true)
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.sizes.count == 2 && metrics.round?.measurements.count == 2 }
        let firstRound = try #require(metrics.round)
        let sizes = metrics.sizes
        #expect(await transport.inspectCount == 2)
        #expect(await transport.statsCount == 2)
        await clock.waitForSleeper(at: first + .seconds(5), count: 2)
        await clock.advance(1)
        await transport.gates.release("networks")
        #expect(await launch.value == .completed(true))
        #expect(model.lifecycle.generation != launchGeneration)
        await model.probeRuntime()
        #expect(metrics.round?.measurements.keys.count == firstRound.measurements.keys.count)
        #expect(metrics.sizes == sizes)
        guard metrics.round != nil else { return }
        await reads.waitUntilEntered("status-\(model.lifecycle.generation)")
        await clock.advance(4)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        #expect(metrics.round?.measurements.values.allSatisfy { $0.rates.cpuCores == 0.39 } == true)
        #expect(await transport.inspectCount == 2)
        #expect(await transport.statsCount == 4)
    }

    @Test func failedContainerListBlocksIdleUntilNextSuccess() async {
        let transport = DashboardIntegrationTransport()
        let model = makeModel(
            clock: DashboardIntegrationClock(), transport: transport, gate: StepGates(), held: [:])
        await transport.setContainerReplies(["[]", "invalid", "[]"])
        await model.refreshContainers()
        await model.refreshNetworks()
        await model.clusters.refresh()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.hasCurrentBuilders }
        #expect(metrics.presentation(runtime: .running).strip?.title == DashboardCopy.idle.title)

        await model.refreshContainers()
        let failed = metrics.presentation(runtime: .running)
        #expect(failed.strip == nil)
        #expect(failed.sections.contains(.running))
        #expect(failed.runningSummary.isEmpty)
        await model.refreshContainers()
        #expect(metrics.presentation(runtime: .running).strip?.title == DashboardCopy.idle.title)
    }

    @Test func failedImageListMakesUnusedImageCountUnknown() async {
        let transport = DashboardIntegrationTransport()
        let disk = DashboardDiskCoordinator {
            try JSONDecoder().decode(
                DashboardDiskUsage.self, from: Data(#"{"LayersSize":42,"Images":[],"Containers":[],"Volumes":[]}"#.utf8)
            )
        }
        let model = makeModel(
            clock: DashboardIntegrationClock(), transport: transport, gate: StepGates(), held: [:], disk: disk)
        await transport.setContainerReplies(["[]"])
        await transport.setImageReplies([#"[{"Id":"alpine","RepoTags":["alpine:latest"]}]"#, "invalid"])
        await model.refreshContainers()
        await model.refreshImages()
        await model.refreshVolumes()
        await model.refreshNetworks()
        await model.clusters.refresh()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { disk.snapshot != nil && metrics.hasCurrentHost && metrics.hasCurrentBuilders }

        let images = ResourceDashboardTarget.diskKind(.images)
        #expect(
            metrics.presentation(runtime: .running).disk.kinds.first { $0.target == images }?.note == "1 of 1 unused")
        await model.refreshImages()
        let inventory = metrics.inventory.forDiskCoverage
        let references = inventory.references(builders: metrics.builders, host: metrics.host)
        #expect(references.unusedImages(inventory.images) == nil)

    }

    @Test func dashboardWarningOutlivesOlderSuccessfulContainerList() async {
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: DashboardIntegrationClock(), transport: transport, gate: StepGates())
        await transport.setContainerReplies(["[]", "invalid", "[]"])
        await transport.gates.hold("containers-1")
        let earlier = Task { await model.refreshContainers() }
        await transport.gates.waitUntilEntered("containers-1")
        await model.refreshContainers()
        let warning = model.containersErrorMessage
        #expect(warning != nil)
        await transport.gates.release("containers-1")
        await earlier.value
        #expect(model.dashboardInventoryWarning == warning)
        await model.refreshContainers()
        #expect(model.dashboardInventoryWarning == nil)
    }

    @Test func offlineDashboardDropsPreviousListWarning() async {
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: DashboardIntegrationClock(), transport: transport, gate: StepGates())
        await transport.setContainerReplies(["invalid"])
        await model.refreshContainers()
        #expect(model.dashboardInventoryWarning != nil)
        model.applyState(socketResponds: false)
        #expect(model.dashboardInventoryWarning == nil)
    }

    private static let heldWorkers: [String: DashboardHeldVM] = [
        "worker": .init(bytes: 64, startIdentity: "worker-pid"),
        "second": .init(bytes: 64, startIdentity: "second-pid"),
    ]

    private func makeModel(
        clock: DashboardIntegrationClock, transport: DashboardIntegrationTransport, gate: StepGates,
        held: [String: DashboardHeldVM] = heldWorkers, disk: DashboardDiskCoordinator? = nil
    ) -> RuntimeViewModel {
        let metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    await gate.pass("scan")
                    return .init(
                        root: root, held: held, helpers: [], complete: true, missing: [])
                }, capacity: { _ in nil }), coordinator: disk)
        let model = RuntimeViewModel(
            socketPath: "/fixture/dashboard.sock", startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport, retryPolicy: .init(maxAttempts: 1, delay: .zero)),
            dashboardMetrics: metrics)
        let runtime = FakeRuntime()
        runtime.socketAnswers = true
        runtime.agentIsRegistered = true
        model.steps = runtime.steps()
        model.steps.bridgeOwner = { _ in nil }
        model.hasCheckedBridgeIdentity = true
        model.clusters = ClusterSectionModel(
            services: .init(
                capability: { .noClusterStart }, list: { .init() }, checkAPI: { _ in .ready },
                run: { _, _ in }, stopForRestart: { _ in }))
        let status = rootStatus
        model.steps.systemStatus = { _ in status }
        model.applyState(socketResponds: true)
        return model
    }
}
