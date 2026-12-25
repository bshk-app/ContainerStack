import Foundation
import Synchronization
import Testing

@testable import ContainerStackCore

@MainActor
struct ClusterRuntimeLifecycleTests {
    @Test(arguments: ["stopped", "failed", "timed out", "unsupported"], [true, false])
    func statusShortCircuitsInventoryAndIsNotRepeatedAfterPreflight(kind: String, hasContext: Bool) async throws {
        let home = try TemporaryHome()
        if hasContext {
            try home.write("contexts:\n- name: dev\n  context:\n    cluster: dev\n", to: home.managed)
        }
        let clock = ClusterTestClock()
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments == ["system", "status"] {
                if kind == "timed out" {
                    clock.advance(by: launch.timeout)
                    throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 10)
                }
                if kind == "failed" { return .init(status: 1, output: "", errorOutput: "transport error") }
                if kind == "stopped" { return .init(status: 1, output: "", errorOutput: "Apiserver is not running") }
            }
            if launch.arguments.last == "--help" { return .init(status: 0, output: "USAGE: cluster") }
            if launch.arguments.contains("list") { Issue.record("Inventory started without capability") }
            return capabilityReply(launch.arguments)
        }
        let lifecycle = makeLifecycle(home, recorder, clock: clock)
        let preparation = await lifecycle.preflight()
        #expect(preparation.question == nil)
        let lines = await lifecycle.stopClusters(preflight: preparation)
        let expected =
            hasContext && ["failed", "timed out"].contains(kind)
            ? ["cluster inventory unknown: running clusters may have been stopped"] : []
        #expect(lines == expected)
        #expect(recorder.launches.filter { $0.arguments == ["system", "status"] }.map(\.timeout) == [.seconds(10)])
        #expect(!recorder.launches.contains { $0.arguments.contains("list") })
        #expect(clock.elapsed == (kind == "timed out" ? .seconds(10) : .zero))
        if kind != "unsupported" {
            #expect(FileManager.default.fileExists(atPath: home.managed.path) == hasContext)
        }
    }

    @Test(arguments: [
        "failed stop", "skipped stop", "already stopped", "unknown inventory", "unknown status", "system stop",
    ])
    func recoveryDiscardsStaleStartEvidence(kind: String) async throws {
        let home = try TemporaryHome()
        let clock = ClusterTestClock()
        let inventory =
            kind == "skipped stop"
            ? clusterInventory(cluster("first"), cluster("dev", day: 2))
            : clusterInventory(cluster("dev", state: kind == "already stopped" ? "stopped" : "running"))
        let recorder = ClusterSpawnRecorder { launch in
            if kind == "unknown status", launch.arguments == ["system", "status"] {
                return .init(status: 1, output: "", errorOutput: "transport error")
            }
            if launch.arguments.contains("list") {
                return .init(status: kind == "unknown inventory" ? 1 : 0, output: inventory)
            }
            if launch.arguments.contains("--time") {
                if kind == "skipped stop" { clock.advance(by: .seconds(116)) }
                return .init(status: kind == "failed stop" ? 1 : 0, output: "")
            }
            return capabilityReply(launch.arguments)
        }
        let commands = makeCommands(home, recorder)
        let record = try #require(KubernetesCluster.decodeList(Data(inventory.utf8)).last)
        try await commands.start(name: record.name)
        #expect(commands.sawSuccessfulStart(of: record))
        if kind == "system stop" {
            RuntimeControlStep.run(executablePath: commands.containerPath, arguments: ["system", "stop"])
                .clearClusterStartEvidenceAfterStep()
        } else {
            let lifecycle = ClusterRuntimeLifecycle(commands: commands, now: clock.now)
            _ = await lifecycle.stopClusters()
        }
        #expect(!commands.sawSuccessfulStart(of: record))
    }

    @Test(arguments: [false, true])
    func failedOrTimedOutInventoryHasOneUnknownLine(timedOut: Bool) async throws {
        let home = try TemporaryHome()
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments == ["cluster", "list", "--format", "json"] {
                if timedOut {
                    throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 20)
                }
                return .init(status: 1, output: "[]", errorOutput: "lost connection")
            }
            return capabilityReply(launch.arguments)
        }
        let lifecycle = makeLifecycle(home, recorder)
        #expect(await lifecycle.stopClusters() == ["cluster inventory unknown"])
        #expect(await lifecycle.preflight().question == "Cluster inventory unknown: running clusters may stop.")
        #expect(!recorder.launches.contains { $0.arguments.contains("--name") })
    }

    @Test func oneBudgetCoversSeveralTimedOutProbesAndTheStops() async throws {
        let home = try TemporaryHome()
        let clock = ClusterTestClock()
        let inventory = clusterInventory(
            cluster("last", day: 3),
            cluster("first", day: 1, count: 2),
            cluster("middle", day: 2, count: 2, state: "degraded"),
            cluster("stopped", day: 4, count: 2, state: "stopped")
        )
        let recorder = ClusterSpawnRecorder { launch in
            switch launch.arguments.prefix(2) {
            case ["cluster", "list"]:
                clock.advance(by: .seconds(20))
                return .init(status: 0, output: inventory)
            case ["exec", "first"], ["exec", "middle"]:
                clock.advance(by: launch.timeout)
                throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 10)
            case ["cluster", "stop"] where launch.arguments.contains("--name"):
                if launch.arguments.contains("first") {
                    clock.advance(by: .seconds(65))
                    return .init(status: 0, output: "first")
                }
                clock.advance(by: launch.timeout)
                throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 15)
            default:
                return capabilityReply(launch.arguments)
            }
        }
        let lifecycle = makeLifecycle(home, recorder, clock: clock)
        var progress: [String] = []
        let result = await lifecycle.stopClusters(progress: { progress.append($0) })

        #expect(
            result == [
                "first: stopped in order. It has more than one node and may not start again.",
                "middle: left to system stop. It has more than one node and may not start again.",
                "last: left to system stop",
            ])
        #expect(progress == ["first", "middle"])
        #expect(
            recorder.launches.filter { $0.arguments.contains("--name") }.map(\.arguments) == [
                ["cluster", "stop", "--name", "first", "--time", "26"],
                ["cluster", "stop", "--name", "middle", "--time", "5"],
            ])
        #expect(clock.elapsed == .seconds(120))
    }

    @Test(arguments: [true, false])
    func removableNodesAreReportedGoneOnlyAfterASecondListing(nodesAreGone: Bool) async throws {
        let home = try TemporaryHome()
        let inventory = clusterInventory(cluster("ephemeral", remove: true))
        let recorder = ClusterSpawnRecorder { launch in
            switch launch.arguments.prefix(2) {
            case ["cluster", "list"]: .init(status: 0, output: inventory)
            case ["cluster", "stop"] where launch.arguments.contains("--name"): .init(status: 0, output: "")
            default: capabilityReply(launch.arguments)
            }
        }
        let lifecycle = ClusterRuntimeLifecycle(
            commands: makeCommands(home, recorder),
            listNodes: { _ in nodesAreGone ? [] : ["ephemeral"] }
        )
        #expect(
            await lifecycle.preflight().question
                == "Cluster ephemeral was created with --rm: its nodes will be removed.")
        let expected = nodesAreGone ? "ephemeral: nodes removed" : "ephemeral: stopped in order. Created with --rm."
        #expect(await lifecycle.stopClusters() == [expected])
    }

    @Test(arguments: [
        ("kind: ClusterConfiguration\ncontrolPlaneEndpoint: \"dev:6443\" # retained", true),
        ("kind: ClusterConfiguration\ncontrolPlaneEndpoint: \"\" # empty", false),
        ("kind: ClusterConfiguration\n# controlPlaneEndpoint: dev:6443", false),
        ("kind: InitConfiguration\ncontrolPlaneEndpoint: dev:6443\n---\nkind: ClusterConfiguration", false),
        ("kind: ClusterConfiguration\nnetworking:\n  controlPlaneEndpoint: dev:6443", false),
    ])
    func endpointProbeUsesOnlyTheRootKeyOfTheClusterConfiguration(yaml: String, proven: Bool) async throws {
        let home = try TemporaryHome()
        let inventory = clusterInventory(cluster("dev", count: 2))
        let recorder = ClusterSpawnRecorder { launch in
            switch launch.arguments.prefix(2) {
            case ["cluster", "list"]: .init(status: 0, output: inventory)
            case ["exec", "dev"]: .init(status: 0, output: yaml)
            default: capabilityReply(launch.arguments)
            }
        }
        let result = await makeLifecycle(home, recorder).preflight().question
        #expect(
            result
                == (proven
                    ? "Cluster dev stops. You can choose whether to start it again after restart."
                    : "Cluster dev has more than one node and may not start again."))
        #expect(
            recorder.launches.contains {
                $0.arguments == ["exec", "dev", "cat", "/etc/kubernetes/kubeadm-config.yaml"]
            })
    }

    @Test(arguments: [true, false])
    func emptyInventoryOrUnsupportedRuntimeAddsNoPromptOrStop(supported: Bool) async throws {
        let home = try TemporaryHome()
        let recorder = ClusterSpawnRecorder { launch in
            if !supported, launch.arguments.first == "cluster" {
                return .init(status: 0, output: "USAGE: cluster <subcommand>")
            }
            if launch.arguments == ["cluster", "list", "--format", "json"] {
                return .init(status: 0, output: "[]")
            }
            return capabilityReply(launch.arguments)
        }
        let lifecycle = makeLifecycle(home, recorder)
        #expect(await lifecycle.preflight().question == nil)
        #expect(await lifecycle.stopClusters() == [])
        #expect(!recorder.launches.contains { $0.arguments.contains("--name") })
    }

    @Test func preflightStopsAtThirtySecondsAndTheTimeToConfirmDoesNotUseTheStopBudget() async throws {
        let home = try TemporaryHome()
        let clock = ClusterTestClock()
        let inventory = clusterInventory(cluster("first", count: 2), cluster("second", day: 2, count: 2))
        let recorder = ClusterSpawnRecorder { launch in
            switch launch.arguments.prefix(2) {
            case ["cluster", "list"]:
                clock.advance(by: .seconds(20))
                return .init(status: 0, output: inventory)
            case ["exec", "first"], ["exec", "second"]:
                clock.advance(by: launch.timeout)
                throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 10)
            default:
                return capabilityReply(launch.arguments)
            }
        }
        let lifecycle = makeLifecycle(home, recorder, clock: clock)
        let preflight = await lifecycle.preflight()
        #expect(clock.elapsed == .seconds(30))
        #expect(preflight.question?.contains("Cluster second has more than one node and may not start again.") == true)
        #expect(recorder.launches.filter { $0.arguments.first == "exec" }.count == 1)
        #expect(!recorder.launches.contains { $0.arguments.contains("--name") })

        clock.advance(by: .seconds(300))
        _ = await lifecycle.stopClusters()
        #expect(
            recorder.launches.filter { $0.arguments.contains("--name") }.map(\.timeout) == [
                .seconds(80), .seconds(80),
            ])
        #expect(clock.elapsed == .seconds(370))
    }

    @Test func aStopWithLessThanFiveSecondsLeftIsNotLaunched() async throws {
        let home = try TemporaryHome()
        let clock = ClusterTestClock()
        let inventory = clusterInventory(cluster("first"), cluster("second", day: 2))
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments.last == "json" { return .init(status: 0, output: inventory) }
            if launch.arguments.contains("first") { clock.advance(by: .seconds(116)) }
            return capabilityReply(launch.arguments)
        }
        let result = await makeLifecycle(home, recorder, clock: clock).stopClusters()
        #expect(result == ["first: stopped in order", "second: left to system stop"])
        #expect(recorder.launches.filter { $0.arguments.contains("--name") }.count == 1)
    }

    @Test(arguments: ["selected", "declined", "replaced", "manual", "failed", "cancelled", "start failed"])
    func restoresOnlyEligibleClustersAfterConfirmation(scenario: String) async throws {
        let home = try TemporaryHome()
        let before = clusterInventory(
            cluster("dev"), cluster("old", state: "stopped"), cluster("temp", remove: true),
            cluster("broken", state: "degraded"), cluster("unstable", count: 2))
        let after = clusterInventory(cluster("dev", day: scenario == "replaced" ? 2 : 1, state: "stopped"))
        let restarted = Mutex(false)
        let started = Mutex(false)
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments.last == "json" {
                return .init(status: 0, output: restarted.withLock { $0 } && !started.withLock { $0 } ? after : before)
            }
            if launch.arguments.contains("--name"), launch.arguments.contains("start"), scenario == "start failed" {
                return .init(status: 1, output: "", errorOutput: "fixture failure")
            }
            if launch.arguments.prefix(2) == ["cluster", "start"], launch.arguments.contains("--name") {
                started.withLock { $0 = true }
            }
            if launch.arguments.contains("--name"), launch.arguments.contains("dev"), scenario == "failed" {
                return .init(status: 1, output: "")
            }
            return capabilityReply(launch.arguments)
        }
        let lifecycle = makeLifecycle(home, recorder)
        let preparation = await lifecycle.preflight()
        _ = await lifecycle.stopClusters(preflight: preparation)
        restarted.withLock { $0 = true }
        let plan = try #require(preparation.recovery)
        #expect(plan.names == (scenario == "failed" ? [] : ["dev"]))
        if scenario == "manual" {
            let stopped = try #require(KubernetesCluster.decodeList(Data(after.utf8)).first)
            ClusterUserStops(home: home.url).record(stopped)
        }
        plan.checkAPI = { _, _ in .ready }
        let report = await plan.restore(
            selected: scenario == "declined" ? [] : ["dev", "old", "temp", "unstable"],
            isCurrent: { scenario != "cancelled" })
        let starts = recorder.launches.filter {
            $0.arguments.prefix(2) == ["cluster", "start"] && $0.arguments.contains("--name")
        }
        #expect(starts.count == (["selected", "start failed"].contains(scenario) ? 1 : 0))
        #expect(report.succeeded == !["start failed", "cancelled"].contains(scenario))
        if scenario == "selected" { #expect(report.lines.first?.contains("started") == true) }
        #expect(plan.names.isEmpty)
    }

    @Test(arguments: ["new", "replacement", "remove", "empty", "unknown"])
    func changedInventoryStopsNothing(scenario: String) async throws {
        let home = try TemporaryHome()
        let changed = Mutex(false)
        let recorder = ClusterSpawnRecorder { launch in
            guard launch.arguments.last == "json" else { return capabilityReply(launch.arguments) }
            if !changed.withLock({ $0 }) {
                return .init(status: 0, output: scenario == "empty" ? "[]" : clusterInventory(cluster("dev")))
            }
            switch scenario {
            case "replacement": return .init(status: 0, output: clusterInventory(cluster("dev", day: 2)))
            case "remove": return .init(status: 0, output: clusterInventory(cluster("dev", remove: true)))
            case "unknown": return .init(status: 1, output: "")
            default: return .init(status: 0, output: clusterInventory(cluster("dev"), cluster("new", remove: true)))
            }
        }
        let lifecycle = makeLifecycle(home, recorder)
        let preflight = await lifecycle.preflight()
        changed.withLock { $0 = true }
        #expect(await lifecycle.stopClusters(preflight: preflight) == nil)
        #expect(!recorder.launches.contains { $0.arguments.contains("--name") })
    }

    @Test func restartExcludesPublicMutationsButCanStopItsOwnClusters() async throws {
        let home = try TemporaryHome()
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments.last == "json" { return .init(status: 0, output: clusterInventory(cluster("dev"))) }
            return capabilityReply(launch.arguments)
        }
        let commands = makeCommands(home, recorder)
        let lifecycle = ClusterRuntimeLifecycle(commands: commands)
        let preparation = await lifecycle.preflight()
        let lease = try ClusterRestartLease(home: home.url)
        defer { withExtendedLifetime(lease) {} }
        await #expect(throws: (any Error).self) { try await commands.create(name: "new", options: []) }
        #expect(await lifecycle.stopClusters(preflight: preparation) == ["dev: stopped in order"])
        #expect(!recorder.launches.contains { $0.arguments.contains("create") })
    }

    @Test func restartLeaseExcludesOtherPlansUntilRelease() throws {
        let home = try TemporaryHome()
        let root = home.url
        do {
            let lease = try ClusterRestartLease(home: root)
            defer { withExtendedLifetime(lease) {} }
            #expect(throws: (any Error).self) { try ClusterRestartLease(home: root) }
        }
        _ = try ClusterRestartLease(home: root)
    }

    private func makeLifecycle(
        _ home: borrowing TemporaryHome, _ recorder: ClusterSpawnRecorder, clock: ClusterTestClock = .init()
    ) -> ClusterRuntimeLifecycle {
        ClusterRuntimeLifecycle(commands: makeCommands(home, recorder), now: clock.now)
    }
}

private func makeCommands(
    _ home: borrowing TemporaryHome, _ recorder: ClusterSpawnRecorder
) -> ClusterCommands {
    ClusterCommands(
        containerPath: home.url.appending(path: "container").path, home: home.url, environment: [:],
        spawn: recorder.spawn,
        capabilityCache: .init(), lock: .init())
}

private func capabilityReply(_ arguments: [String]) -> ProcessRunner.Result {
    .init(status: 0, output: arguments.last == "--help" ? "USAGE: cluster \(arguments[1])" : "test build")
}

private func clusterInventory(_ entries: String...) -> String {
    "[" + entries.joined(separator: ",") + "]"
}

private func cluster(
    _ name: String, day: Int = 1, remove: Bool = false, count: Int = 1, state: String = "running"
) -> String {
    let workers = (1..<count).map { _ in ",{\"name\":\"worker\",\"roles\":[\"worker\"]}" }.joined()
    return """
        {"configuration":{"name":"\(name)","creationDate":"2026-11-0\(day)T00:00:00Z","kubernetesVersion":"v1",
        "remove":\(remove),"sharedImageStore":false,
        "nodes":[{"name":"\(name)","roles":["control-plane"]}\(workers)]},
        "status":{"state":"\(state)","nodes":[]}}
        """
}

private final class ClusterTestClock: Sendable {
    private let started = ContinuousClock.now
    private let offset = Mutex(Duration.zero)

    var elapsed: Duration { offset.withLock { $0 } }
    func now() -> ContinuousClock.Instant { started + elapsed }
    func advance(by duration: Duration) { offset.withLock { $0 += duration } }
}
