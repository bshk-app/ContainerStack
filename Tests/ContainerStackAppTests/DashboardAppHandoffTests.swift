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

        // This checkpoint isolates the real app handoff before the cold-entry loop itself.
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

    @Test func cancelledStackReloadCannotReplaceACompletedReload() async {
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
        old.cancel()
        await model.refreshStacks(readConfig: { _ in nil }, readStatus: { _ in [status] })
        await reads.release("old")
        await old.value
        #expect(model.stackStatuses[stack.id] == [status])
        #expect(model.stackMessage == nil)
    }

    @Test func probeRecoveryTriggersTheOpenStacksReload() async {
        let transport = GatedDockerTransport(answers: [
            "/_ping": "OK", "/version": "{}", "/info": "{}", "/containers/json": "[]",
            "/images/json": "[]", "/volumes": #"{"Volumes":[]}"#, "/networks": "[]",
        ])
        let model = RuntimeViewModel(
            socketPath: "/fixture/dashboard.sock", startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport))
        let runtime = FakeRuntime()
        runtime.socketAnswers = true
        model.steps = runtime.steps()
        model.hasCheckedBridgeIdentity = true
        model.applyState(socketResponds: false)
        let stack = ComposeStack(name: "demo", fileURL: URL(fileURLWithPath: "/fixture/compose.yaml"))
        let status = ComposeServiceStatus(
            name: "worker", state: "running", health: nil, publishedPorts: [], isRunning: true)
        model.stacks = [stack]
        let revision = model.stackRefreshRevision

        await model.probeRuntime()
        #expect(model.isHealthy)
        #expect(model.stackRefreshRevision == revision + 1)
        if model.stackRefreshRevision != revision {
            await model.refreshStacks(readConfig: { _ in nil }, readStatus: { _ in [status] })
        }
        #expect(model.stackStatuses[stack.id] == [status])
    }

    private func makeModel(
        clock: DashboardIntegrationClock, transport: DashboardIntegrationTransport, gate: StepGates
    ) -> RuntimeViewModel {
        let metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    await gate.pass("scan")
                    return .init(
                        root: root,
                        held: [
                            "worker": .init(bytes: 64, startIdentity: "worker-pid"),
                            "second": .init(bytes: 64, startIdentity: "second-pid"),
                        ], helpers: [], complete: true, missing: [])
                }, capacity: { _ in nil }))
        let model = RuntimeViewModel(
            socketPath: "/fixture/dashboard.sock", startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport, retryPolicy: .init(maxAttempts: 1, delay: .zero)),
            dashboardMetrics: metrics)
        model.steps = FakeRuntime().steps()
        let status = rootStatus
        model.steps.systemStatus = { _ in status }
        model.applyState(socketResponds: true)
        return model
    }
}
