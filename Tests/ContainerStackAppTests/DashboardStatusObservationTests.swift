import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@Suite @MainActor struct DashboardStatusObservationTests {
    private static let missing = "/dev/null/dashboard-fixture"
    private static let running = "status running\npaths.appRoot \(missing)"
    private static let compatible =
        "status running\nserver.version 1.8.0\npaths.installRoot /fixture/bundled\nclient.commit abc\nserver.commit abc"
    private static let incompatible = "status running\nserver.version 1.7.1\npaths.installRoot /fixture/old"
    private static let stopped = "status stopped"

    @Test func acceptsStatusMetadataAndRejectsAnOlderCompletion() async {
        let reader = DashboardRootReader()
        let start = ContinuousClock.now
        let latest = DashboardStatusRead(
            output: "status running\npaths.appRoot /fixture/Custom Storage/", startedAt: start,
            executable: "/fixture/new/container", generation: 4)
        await reader.accept(latest)
        await reader.accept(
            DashboardStatusRead(
                output: "", startedAt: start - .seconds(1), executable: "/fixture/old/container", generation: 3))

        #expect(await reader.latest?.read == latest)
        #expect(await reader.latest?.root == "/fixture/Custom Storage")
    }

    @Test(arguments: ["", "status stopped", "status running", "status running\npaths.appRoot relative"])
    func newerReadWithoutAnAbsoluteRootClearsIt(output: String) async {
        let reader = DashboardRootReader()
        let start = ContinuousClock.now
        await reader.accept(
            DashboardStatusRead(output: Self.running, startedAt: start, executable: "/fixture/bin", generation: 1))
        let latest = DashboardStatusRead(
            output: output, startedAt: start + .seconds(1), executable: "/fixture/bin", generation: 1)
        await reader.accept(latest)

        #expect(await reader.latest?.read == latest)
        #expect(await reader.latest?.root == nil)
    }

    @Test func routineReadKeepsThePreviousObservationUntilItSettles() async throws {
        let (model, _) = makeModel()
        model.steps.systemStatus = { _ in Self.running }
        let earliest = ContinuousClock.now
        #expect(await model.systemStatusOutput() == Self.running)
        let first = try await observation(of: Self.running, on: model)
        #expect(first.root == Self.missing)
        #expect(first.read.startedAt >= earliest)
        #expect(first.read.executable == model.runtimeConfiguration().containerPath)
        let generation = model.lifecycle.generation
        #expect(first.read.generation == generation)

        let read = await holdStatus(Self.stopped, then: Self.running, on: model)
        defer { Task { await read.gates.release("held") } }
        let turn = model.admit(.start, origin: .user)
        guard case .run(let token) = turn else {
            Issue.record("Start was not admitted")
            return
        }
        defer { _ = model.lifecycle.finish(token) }
        #expect(await model.dashboardRootReader.latest?.read == first.read)
        await read.gates.release("held")
        #expect(await read.task.value == Self.stopped)

        let last = try await observation(of: Self.stopped, on: model)
        #expect(last.root == nil)
        #expect(last.read.startedAt > first.read.startedAt)
        #expect(last.read.generation == generation)
    }

    @Test func automaticAdvisoryStartsItsOwnReadAndKeepsItsCache() async throws {
        let (model, runtime) = makeModel()
        model.applyState(socketResponds: true)
        runtime.socketAnswers = true
        model.steps.bridgeOwner = { _ in nil }
        let read = await holdStatus(Self.stopped, then: Self.running, on: model)
        defer { Task { await read.gates.release("held") } }

        #expect(
            await settled(
                Task {
                    await model.probeRuntime()
                    return true
                }) == true)
        #expect(model.runtimeState == .detached(appRoot: Self.missing))
        #expect(await read.gates.count("fresh") == 1)
        let first = try #require(await model.dashboardRootReader.latest)
        await read.gates.release("held")
        #expect(await read.task.value == Self.stopped)

        let secondStarted = ContinuousClock.now
        await model.probeRuntime()
        #expect(model.runtimeState == .detached(appRoot: Self.missing))
        let freshReads = await read.gates.count("fresh")
        if freshReads == 1 {
            #expect(secondStarted - first.read.startedAt < .seconds(30))
        } else {
            #expect(freshReads == 2)
            let latest = try #require(await model.dashboardRootReader.latest)
            #expect(latest.read.startedAt - first.read.startedAt >= .seconds(30))
        }
    }

    @Test func restartProofIsFreshAfterFailedPingWithDashboardReadHeld() async throws {
        let (model, runtime) = makeModel()
        model.steps.systemStatus = { _ in Self.running }
        _ = await model.systemStatusOutput()
        _ = try await observation(of: Self.running, on: model)
        let read = await holdStatus(Self.running, then: Self.stopped, on: model)
        defer { Task { await read.gates.release("held") } }
        runtime.pingError = DockerAPIError.httpStatus(500, message: "lost connection")
        let status = model.steps.systemStatus
        model.steps.systemStatus = { path in
            #expect(await runtime.gates.count("ping") == 1)
            return await status(path)
        }
        model.steps.control = { step in
            #expect(FakeRuntime.name(of: step) == "stopBridge")
            throw CocoaError(.fileWriteNoPermission)
        }

        #expect(
            await settled(
                Task {
                    await model.probeRuntime()
                    return true
                }) == true)
        #expect(model.runtimeFailure?.hasPrefix("Restart failed at Stopping Docker bridge") == true)
        #expect(await runtime.gates.count("ping") == 1)
        try #require(await read.gates.count("fresh") == 1)
        _ = try await observation(of: Self.stopped, on: model)
        await read.gates.release("held")
        #expect(await read.task.value == Self.running)
    }

    @Test func staleBridgeAdoptionUsesFreshStatusAndTheSuppliedExecutable() async throws {
        let (model, _) = makeModel()
        let configured = model.runtimeConfiguration()
        let supplied = RuntimeProcessConfiguration(
            containerPath: "/fixture/supplied/container", socktainerPath: configured.socktainerPath,
            containerInstallRoot: configured.containerInstallRoot)
        model.steps.systemStatus = { _ in Self.compatible }
        _ = await model.systemStatusOutput()
        _ = try await observation(of: Self.compatible, on: model)
        let read = await holdStatus(
            Self.compatible, then: Self.incompatible, on: model, expectedPath: supplied.containerPath)
        defer { Task { await read.gates.release("held") } }

        try #require(await settled(Task { await model.deferBundledUpdate(supplied, adoptingBridge: true) }) == true)
        #expect(model.runtimeUpdateMessage?.contains("1.7.1") == true)
        let update = try await observation(of: Self.incompatible, on: model)
        #expect(update.read.executable == supplied.containerPath)
        await read.gates.release("held")
        #expect(await read.task.value == Self.compatible)

        model.applyState(socketResponds: true)
        await model.adoptBridgeIfStale(observed: model.lifecycle.generation)
        #expect(await read.gates.count("fresh") == 2)
        #expect(!model.hasCheckedBridgeIdentity)
    }

    @Test func helperLaunchChecksCompatibilityAfterAnOlderStatus() async throws {
        let (model, runtime) = makeModel()
        model.steps.systemStatus = { _ in Self.compatible }
        _ = await model.systemStatusOutput()
        _ = try await observation(of: Self.compatible, on: model)
        let gate = StepGates()
        model.steps.systemStatus = { _ in
            await gate.pass("fresh")
            return Self.incompatible
        }

        #expect(await model.run(.start, origin: .user) == .completed(false))
        #expect(await gate.count("fresh") == 1)
        #expect(runtime.spawned.isEmpty)
        #expect(model.runtimeFailure?.contains("1.7.1") == true)
    }

    @Test func bridgeOnlyRestartChecksCompatibilityWithAnotherReadHeld() async {
        let (model, runtime) = makeModel()
        let read = await holdStatus(Self.compatible, then: Self.incompatible, on: model)
        defer { Task { await read.gates.release("held") } }

        #expect(
            await settled(Task { await model.run(.restartBridge(replacingSibling: false), origin: .user) })
                == .completed(false))
        #expect(await read.gates.count("fresh") == 1)
        #expect(runtime.performed.isEmpty)
        #expect(model.runtimeFailure?.contains("1.7.1") == true)
        await read.gates.release("held")
        #expect(await read.task.value == Self.compatible)
    }

    @Test func successfulFullRefreshUsesAFreshAdvisoryAndUpdatesItsCache() async throws {
        let (model, _) = makeModel()
        model.steps.systemStatus = { _ in Self.stopped }
        _ = await model.systemStatusOutput()
        _ = try await observation(of: Self.stopped, on: model)
        let read = await holdStatus(Self.stopped, then: Self.running, on: model)
        defer { Task { await read.gates.release("held") } }
        let snapshot = try RuntimeHealthSnapshot(
            pingOK: true,
            version: JSONDecoder().decode(DockerVersion.self, from: Data("{}".utf8)),
            info: JSONDecoder().decode(DockerInfo.self, from: Data("{}".utf8)))
        await model.refresh(health: { snapshot })

        #expect(model.snapshot != nil)
        #expect(model.runtimeState == .foreignBridge(ForeignBridge(socketPath: model.socketPath)))
        #expect(await read.gates.count("fresh") == 1)
        #expect(await model.throttledMissingAppRoot() == Self.missing)
        #expect(await read.gates.count("fresh") == 1)
        await read.gates.release("held")
        #expect(await read.task.value == Self.stopped)
    }

    @Test(arguments: [false, true])
    func failedFullRefreshAppliesOnlyCurrentStatus(superseded: Bool) async throws {
        let (model, _) = makeModel()
        model.applyState(socketResponds: true)
        let gate = StepGates()
        await gate.hold("status")
        model.steps.systemStatus = { _ in
            await gate.pass("status")
            return Self.running
        }
        let refresh = Task {
            await model.refresh(health: { throw DockerAPIError.httpStatus(500, message: "fixture") })
        }
        await gate.waitUntilEntered("status")
        #expect(model.inventoryEpoch == 1)
        if superseded { model.clearInventoryForStop() }
        await gate.release("status")
        await refresh.value

        #expect(await gate.count("status") == 1)
        let observed = try await observation(of: Self.running, on: model)
        #expect(observed.root == Self.missing)
        #expect(model.runtimeState == (superseded ? .running : .offline("fixture")))
    }

    private func makeModel() -> (RuntimeViewModel, FakeRuntime) {
        let model = RuntimeViewModel(
            socketPath: "/dev/null/dashboard.sock", startsRuntime: false,
            client: DockerAPIClient(
                transport: GatedDockerTransport(answers: [:]),
                retryPolicy: DockerRetryPolicy(maxAttempts: 1, delay: .zero)))
        let runtime = FakeRuntime()
        model.steps = runtime.steps()
        model.steps.spawnHelper = {
            Issue.record("The status check let the helper launch")
            throw CocoaError(.fileWriteUnknown)
        }
        model.steps.configuration = { socket in
            RuntimeProcessConfiguration(
                containerPath: "/fixture/bundled/bin/container", socktainerPath: "/fixture/bridge", socketPath: socket,
                containerInstallRoot: "/fixture/bundled")
        }
        return (model, runtime)
    }

    private func holdStatus(
        _ held: String, then fresh: String, on model: RuntimeViewModel, expectedPath: String? = nil
    ) async -> (task: Task<String, Never>, gates: StepGates) {
        let gates = StepGates()
        await gates.hold("held")
        var count = 0
        model.steps.systemStatus = { path in
            count += 1
            if count == 1 {
                await gates.pass("held")
                return held
            }
            if count == 2, let expectedPath { #expect(path == expectedPath) }
            await gates.pass("fresh")
            return fresh
        }
        let task = Task { await model.systemStatusOutput() }
        await gates.waitUntilEntered("held")
        return (task, gates)
    }

    private func observation(of output: String, on model: RuntimeViewModel) async throws
        -> DashboardRootReader.Observation
    {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if let latest = await model.dashboardRootReader.latest, latest.read.output == output { return latest }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ObservationTimeout()
    }

    private struct ObservationTimeout: Error {}
}
