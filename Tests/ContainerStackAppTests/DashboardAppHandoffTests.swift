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
        model.applyState(socketResponds: false)
        let epoch = model.inventoryEpoch
        await transport.setContainerReplies(["invalid"])
        await model.refreshContainers()
        #expect(model.inventoryEpoch == epoch)
        #expect(model.dashboardInventory.failedLists == [.containers])
        #expect(model.containersErrorMessage != nil)
        #expect(model.dashboardInventoryWarning == nil)
    }

    @Test func launchAgentRestartDropsOldVMsAndReloadsDiscoveredStackAfterListRecovery() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport, gate: StepGates(), held: [:])
        let root = FileManager.default.temporaryDirectory
        model.steps.systemStatus = { _ in "status running\npaths.appRoot \(root.path)" }
        let restart = StepGates()
        model.steps.control = { step in
            if case .kickstartAgent = step { await restart.pass("kickstart") }
        }
        let containers = composeRows([("worker", "demo", "compose.yaml")])
        await transport.setContainerReplies([containers, "invalid response", containers])
        await model.refreshContainers()
        let stack = try #require(model.allStacks.first)
        let oldStatus = serviceStatus("old worker")
        let newStatus = serviceStatus("new worker")
        await model.refreshStacks(readConfig: { _ in nil }, readStatus: { _ in [oldStatus] })
        #expect(model.stackStatuses[stack.id] == [oldStatus])
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.sizes.count == 1 && metrics.round?.measurements.count == 1 }
        let oldRoundID = try #require(metrics.round?.id)
        let epoch = model.inventoryEpoch
        let revision = model.stackRefreshRevision

        await clock.advance(1)
        await restart.hold("kickstart")
        let operation = Task { await model.run(.restart(replacingSibling: false), origin: .user) }
        await restart.waitUntilEntered("kickstart")
        #expect(model.inventoryEpoch != epoch)
        #expect(model.allStacks.isEmpty)
        #expect(model.stackStatuses.isEmpty)
        #expect(metrics.sizes.isEmpty)
        #expect(metrics.round == nil)
        await restart.release("kickstart")
        #expect(await operation.value == .completed(true))
        #expect(model.stackRefreshRevision == revision)
        #expect(model.stackStatuses.isEmpty)

        let openStacks = Task {
            await awaitDashboardValue { model.stackRefreshRevision != revision }
            guard !Task.isCancelled else { return }
            await model.refreshStacks(readConfig: { _ in nil }, readStatus: { _ in [newStatus] })
        }
        await model.refreshContainers()
        #expect(model.stackRefreshRevision != revision)
        if model.stackRefreshRevision == revision { openStacks.cancel() }
        await openStacks.value
        #expect(model.stackStatuses[stack.id] == [newStatus])
        guard model.inventoryEpoch != epoch else { return }
        await awaitDashboardValue { metrics.sizes.count == 1 }
        if metrics.round?.measurements.isEmpty == true { await clock.advance(5) }
        await awaitDashboardValue { metrics.round?.measurements.count == 1 && metrics.sizes.count == 1 }
        #expect(metrics.round?.id != oldRoundID)
        #expect(metrics.round?.cpuCores == nil)
        #expect(await transport.inspectCount == 2)
        #expect(await transport.statsCount == 2)
    }

    @Test func cancelledLatestStackReloadAllowsEarlierReloadToPublish() async {
        let model = RuntimeViewModel(startsRuntime: false)
        let gates = StepGates()
        let stack = ComposeStack(name: "demo", fileURL: URL(fileURLWithPath: "/fixture/compose.yaml"))
        let oldStatus = serviceStatus("launch")
        let newStatus = serviceStatus("window")
        model.stacks = [stack]
        await gates.hold("launch")
        await gates.hold("window")
        let launch = Task {
            await model.refreshStacks(
                readConfig: { _ in nil },
                readStatus: { _ in
                    await gates.pass("launch")
                    return [oldStatus]
                })
        }
        await gates.waitUntilEntered("launch")
        let window = Task {
            await model.refreshStacks(
                readConfig: { _ in nil },
                readStatus: { _ in
                    await gates.pass("window")
                    return [newStatus]
                })
        }
        await gates.waitUntilEntered("window")
        window.cancel()
        await gates.release("window")
        await window.value
        await gates.release("launch")
        await launch.value
        #expect(model.stackStatuses[stack.id] == [oldStatus])
        #expect(model.stackMessage == nil)
    }

    @Test func sameEpochBridgeRestartReloadsStacksAfterItsContainerList() async {
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: DashboardIntegrationClock(), transport: transport, gate: StepGates())
        model.steps.systemStatus = { _ in "" }
        let published = composeRows([("worker", "demo", "compose.yaml")])
        await transport.setContainerReplies([published, published])
        await model.refreshContainers()
        let revision = model.stackRefreshRevision
        let epoch = model.inventoryEpoch
        #expect(await model.run(.restartBridge(replacingSibling: false), origin: .user) == .completed(true))
        #expect(model.inventoryEpoch == epoch)
        #expect(model.stackRefreshRevision > revision)
    }

    @Test func newDiscoveredProjectInSameEpochReloadsStacks() async {
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: DashboardIntegrationClock(), transport: transport, gate: StepGates())
        await transport.setContainerReplies([
            "[]", composeRows([("worker", "demo", "compose.yaml")]),
            composeRows([("worker", "demo", "overridden.yaml")]),
        ])
        await model.refreshContainers()
        let revision = model.stackRefreshRevision
        let epoch = model.inventoryEpoch
        await model.refreshContainers()
        #expect(model.inventoryEpoch == epoch)
        #expect(model.allStacks.map(\.name) == ["demo"])
        #expect(model.stackRefreshRevision > revision)

        let beforeFileChange = model.stackRefreshRevision
        await model.refreshContainers()
        #expect(model.allStacks.first?.fileURL.lastPathComponent == "overridden.yaml")
        #expect(model.stackRefreshRevision > beforeFileChange)
    }

    @Test func reorderedContainersWithConflictingConfigFilesKeepStackIdentity() async {
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: DashboardIntegrationClock(), transport: transport, gate: StepGates())
        let front = ("front", "demo", "front.yaml")
        let back = ("back", "demo", "back.yaml")
        await transport.setContainerReplies([composeRows([front, back]), composeRows([back, front])])
        await model.refreshContainers()
        let ids = model.allStacks.map(\.id)
        let revision = model.stackRefreshRevision
        await model.refreshContainers()
        #expect(ids.count == 1)
        #expect(model.allStacks.map(\.id) == ids)
        #expect(model.stackRefreshRevision == revision)
    }

    @Test func failedContainerAndVolumeListsMakeDiskBreakdownUnknown() async {
        let transport = DashboardIntegrationTransport()
        let disk = DashboardDiskCoordinator {
            let payload = #"""
                {"LayersSize":0,"Containers":[{"Id":"worker","Names":["/worker"],"SizeRw":2048}],
                 "Volumes":[{"Name":"storage","UsageData":{"Size":4096}}]}
                """#
            return try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(payload.utf8))
        }
        let model = makeModel(
            clock: DashboardIntegrationClock(), transport: transport, gate: StepGates(),
            held: ["survivor": .init(bytes: 32)], disk: disk)
        await transport.setContainerReplies([
            #"[{"Id":"worker","Names":["/worker"],"State":"exited","Mounts":[]}]"#, "bad",
        ])
        await transport.setVolumeReplies([#"{"Volumes":[{"Name":"storage","Driver":"local"}]}"#, "bad"])
        await model.refreshContainers()
        await model.refreshImages()
        await model.refreshVolumes()
        await model.refreshNetworks()
        await model.clusters.refresh()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { disk.snapshot != nil && metrics.hasCurrentHost && metrics.hasCurrentBuilders }
        let stopped = ResourceDashboardTarget.unused(.containers)
        let unused = ResourceDashboardTarget.unused(.volumes)
        let before = metrics.presentation(runtime: .running).disk.breakdown
        #expect(before.first { $0.target == stopped }?.bytes == 2048)
        #expect(before.first { $0.target == unused }?.bytes == 4096)

        let offline = RuntimeState.offline("Fixture")
        #expect(metrics.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
        await model.refreshContainers()
        #expect(metrics.presentation(runtime: offline).strip?.detail == "Fixture")
        await model.refreshVolumes()
        let failed = metrics.presentation(runtime: .running).disk.breakdown
        #expect(failed.first { $0.target == stopped }?.note?.contains("Stopped unknown") == true)
        #expect(failed.first { $0.target == unused }?.note?.contains("Unused unknown") == true)
    }

    @Test(arguments: [false, true])
    func rootChangesResetStatsAndInspectExactlyOnce(firstRootMissing: Bool) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport, gate: StepGates(), held: [:])
        let root = firstRootMissing ? "status stopped" : "status running\npaths.appRoot /fixture/first"
        model.steps.systemStatus = { _ in root }
        await transport.setContainerReplies([composeRows([("worker", "demo", "compose.yaml")])])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.count == 1 && metrics.sizes.count == 1 }
        let priorRound = try #require(metrics.round?.id)
        #expect(await transport.statsCount == 1)
        #expect(await transport.inspectCount == 1)
        await clock.advance(1)
        model.steps.systemStatus = { _ in "status running\npaths.appRoot /fixture/second" }
        _ = await model.systemStatusOutput()
        #expect(metrics.round?.id != priorRound)
        guard metrics.round?.id != priorRound else { return }
        await awaitDashboardValue { metrics.round?.measurements.count == 1 && metrics.sizes.count == 1 }
        #expect(metrics.round?.cpuCores == nil)
        #expect(await transport.statsCount == 2)
        #expect(await transport.inspectCount == 2)
    }

    @Test func coldLaunchSamplesFirstContainerListWithoutLosingAnInterval() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let names = (1...6).map { "worker-\($0)" }
        let held = Dictionary(
            uniqueKeysWithValues: names.map {
                ($0, DashboardHeldVM(bytes: 64, startIdentity: "pid-\($0)"))
            })
        let model = makeModel(clock: clock, transport: transport, gate: StepGates(), held: held)
        let root = FileManager.default.temporaryDirectory
        model.steps.systemStatus = { _ in "status running\npaths.appRoot \(root.path)" }
        model.applyState(socketResponds: false)
        let rows = names.map {
            #"{"Id":"\#($0)","Names":["/\#($0)"],"State":"running"}"#
        }.joined(separator: ",")
        await transport.setContainerReplies(["[\(rows)]"])
        for gate in ["containers-1", "list", "networks"] { await transport.gates.hold(gate) }

        let admitted = model.admit(.start, origin: .launch)
        let launch = Task { await model.execute(.start, admitted) }
        let start = clock.now
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task {
                for gate in ["containers-1", "list", "networks"] { await transport.gates.release(gate) }
            }
        }
        let metrics = model.dashboardMetrics
        await transport.gates.waitUntilEntered("containers-1")
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.runtime.canReadSocket }
        let beforeList = metrics.presentation(runtime: .running)
        #expect(beforeList.running.map(\.name) == ["Other VMs"])
        #expect(metrics.targets.isEmpty)
        #expect(!metrics.hasCurrentBuilders)
        #expect(await transport.statsCount == 0)
        await clock.waitForSleeper(at: start + .seconds(5))

        await clock.advance(1)
        let firstListTime = clock.now
        await transport.gates.release("containers-1")
        await transport.gates.waitUntilEntered("networks")
        await awaitDashboardValue { metrics.targets.count == 6 && metrics.sizes.count == 6 }
        await awaitDashboardValue { metrics.round != nil }
        let beforeTick = try #require(metrics.round)
        let keptSamples = beforeTick.measurements.values.count { $0.stats != nil }
        #expect(keptSamples == 6)
        #expect(await transport.statsCount == 6)

        await transport.gates.release("list")
        await awaitDashboardValue { metrics.hasCurrentBuilders }
        await transport.gates.release("networks")
        #expect(await launch.value == .completed(true))
        if keptSamples == 0 {
            await clock.waitForSleeper(at: start + .seconds(5), count: 2)
            await clock.advance(4)
            await awaitDashboardValue { metrics.round?.measurements.values.count { $0.stats != nil } == 6 }
        }
        let firstKeptAt = clock.now
        #expect(firstKeptAt == firstListTime)
        #expect(metrics.round?.cpuCores == nil)
        let sampled = metrics.presentation(runtime: .running)
        #expect(sampled.budgets?.cpu.statusText == "Measuring")
        #expect(
            sampled.running.allSatisfy {
                $0.cpuText == "Measuring" && $0.transferText(.network) == "—" && $0.transferText(.io) == "—"
            })
        await clock.waitForSleeper(at: firstKeptAt + .seconds(5))
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        #expect(clock.now - firstListTime == .seconds(5))
        #expect(metrics.round?.measurements.values.allSatisfy { $0.rates.cpuCores == 0.39 } == true)
        #expect(await transport.inspectCount == 6)
        #expect(await transport.statsCount == 12)
    }

    private func serviceStatus(_ name: String) -> ComposeServiceStatus {
        .init(name: name, state: "running", health: nil, publishedPorts: [], isRunning: true)
    }

    private func composeRows(_ containers: [(id: String, project: String, file: String)]) -> String {
        let rows = containers.map { id, project, file in
            #"""
            {"Id":"\#(id)","Names":["/\#(id)"],"State":"running","Labels":{
              "com.docker.compose.project":"\#(project)",
              "com.docker.compose.project.config_files":"/fixture/\#(file)"}}
            """#
        }
        return "[" + rows.joined(separator: ",") + "]"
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
