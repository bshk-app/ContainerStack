import DiagnosticTestSupport
import Foundation
import Synchronization
import Testing

@testable import ContainerStackCore

struct ClusterDiagnosticsTests {
    @Test(arguments: ["exit", "timeout", "json"], [false, true])
    func manualStopRetriesInventoryAfterSuccess(failure: String, secondReadSucceeds: Bool) async throws {
        let home = try TemporaryHome()
        let isStopped = Mutex(false)
        let inventory = "[\(clusterJSON("sandbox", state: "stopped"))]"
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments.prefix(2) == ["cluster", "stop"] {
                isStopped.withLock { $0 = true }
                return .init(status: 0, output: "")
            }
            if isStopped.withLock({ $0 }), secondReadSucceeds {
                return .init(status: 0, output: inventory)
            }
            switch failure {
            case "exit": return .init(status: 1, output: "")
            case "timeout":
                throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 20)
            default: return .init(status: 0, output: "{")
            }
        }
        let commands = ClusterCommands(
            containerPath: "/fake/container", home: home.url, environment: [:],
            spawn: recorder.spawn, capabilityCache: .init(), lock: .init())
        try await commands.stop(name: "sandbox")
        #expect(recorder.launches.map { $0.arguments[1] } == ["list", "stop", "list"])
        let cluster = try #require(KubernetesCluster.decodeList(Data(inventory.utf8)).first)
        let expected = secondReadSucceeds ? ["sandbox": cluster.creationDate] : [:]
        #expect(commands.userStops.read() == expected)
    }

    @Test func listsClusterWarningsWithTheirNamesAndActions() async throws {
        let home = try TemporaryHome()
        let clusters =
            "["
            + [
                clusterJSON("stopped", state: "stopped"),
                clusterJSON("degraded", state: "degraded"),
                clusterJSON("broken", state: "running"),
                clusterJSON("missing", state: "stopped"),
            ].joined(separator: ",") + "]"
        let transport = nodeTransport(present: ["stopped", "degraded", "broken"])
        let commands = clusterCommands(home, inventory: clusters)
        let check = await ClusterDiagnostics(
            commands: commands, client: DockerAPIClient(transport: transport),
            probe: { _, _, _ in .notReady }
        ).run()
        #expect(check.id == .clusters)
        #expect(check.verdict == .warning)
        #expect(check.summary == "Kubernetes: 4 clusters, 1 running")
        let lines = check.detail?.split(separator: "\n") ?? []
        #expect(
            lines.filter { $0.hasPrefix("stopped:") } == [
                "stopped: Stopped · v1 · 1 node · kubeconfig context no. "
                    + "Start it in Kubernetes or with `cstack cluster start stopped`."
            ])
        #expect(check.detail?.contains("degraded: Degraded") == true)
        #expect(check.detail?.contains("broken: API not ready") == true)
        #expect(
            lines.filter { $0.hasPrefix("missing:") } == [
                "missing: Stopped · v1 · 1 node · kubeconfig context no. Node missing: missing."
            ])
        #expect(check.detail?.contains("broken: no context in the app kubeconfig") == true)
        #expect(check.detail?.contains("Likely cause:") == false)
    }

    @Test func stoppedClusterDetailOmitsAPIReadiness() throws {
        let cluster = try #require(
            KubernetesCluster.decodeList(Data("[\(clusterJSON("sandbox", state: "stopped"))]".utf8)).first)
        let detail = ClusterDiagnostics.clusterDetail(cluster, status: .notReady, hasContext: true)
        #expect(!detail.contains("API not ready"))
        #expect(detail.hasPrefix("sandbox: Stopped · v1 · 1 node · kubeconfig context yes"))
    }

    @Test(arguments: [
        "manual", "restart", "failed stop", "start", "create", "delete",
        "failed delete", "recreated", "absent", "corrupt", "manual then lifecycle",
    ])
    @MainActor func doctorUsesManualStopIntent(cause: String) async throws {
        let home = try TemporaryHome()
        let runningJSON = "[\(clusterJSON("sandbox", state: "running"))]"
        let failedCommand = cause.hasPrefix("failed ") ? String(cause.dropFirst("failed ".count)) : nil
        let running = clusterCommands(home, inventory: runningJSON, failedCommand: failedCommand)
        let lifecycle = ClusterRuntimeLifecycle(commands: running)
        let file = home.url.appending(path: ".containerstack/cluster-user-stops.json")
        try home.write("contexts:\n- name: sandbox\n", to: home.managed)
        let cluster = try #require(KubernetesCluster.decodeList(Data(runningJSON.utf8)).first)
        if ["start", "create", "delete", "failed delete", "recreated"].contains(cause) {
            _ = await lifecycle.stopClusters()
            try JSONEncoder().encode(["sandbox": cluster.creationDate]).write(to: file)
        }

        switch cause {
        case "manual": try await running.stop(name: "sandbox")
        case "manual then lifecycle":
            try await running.stop(name: "sandbox")
            // The lifecycle still has a running inventory when its stop command reaches this name.
            _ = await lifecycle.stopClusters()
        case "restart": _ = await lifecycle.stopClusters()
        case "failed stop":
            await #expect(throws: ClusterCommandError.self) { try await running.stop(name: "sandbox") }
        case "start": try await running.start(name: "sandbox")
        case "create": try await running.create(name: "sandbox", options: [])
        case "delete": try await running.delete(name: "sandbox")
        case "failed delete":
            await #expect(throws: ClusterCommandError.self) { try await running.delete(name: "sandbox") }
        case "corrupt": try Data("broken".utf8).write(to: file)
        default: break
        }
        let normal = ["manual", "manual then lifecycle", "failed delete"].contains(cause)
        try expectUserStopRecord(at: file, cause: cause, normal: normal, creationDate: cluster.creationDate)

        let stopped = clusterJSON("sandbox", state: "stopped")
        let inventory =
            cause == "recreated"
            ? stopped.replacingOccurrences(of: "2026-11-01", with: "2026-11-02") : stopped
        let commands = clusterCommands(home, inventory: "[\(inventory)]")
        let check = await ClusterDiagnostics(
            commands: commands, client: DockerAPIClient(transport: nodeTransport(present: ["sandbox"])),
            probe: { _, _, _ in
                Issue.record("Stopped clusters should not be probed")
                return .notReady
            }
        ).run()
        #expect(check.verdict == (normal ? .ok : .warning))
        let report = DiagnosticReport(checks: [check], ranAt: .distantPast)
        let line = "sandbox: Stopped · v1 · 1 node · kubeconfig context yes"
        let hint = normal ? "" : ". Start it in Kubernetes or with `cstack cluster start sandbox`."
        #expect(DoctorTextRenderer.render(report) == "Kubernetes: 1 cluster, 0 running\n\(line)\(hint)")
    }

    private func expectUserStopRecord(at file: URL, cause: String, normal: Bool, creationDate: Date) throws {
        if normal {
            let records = try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: file))
            #expect(records == ["sandbox": creationDate])
        } else if ["start", "create", "delete"].contains(cause) {
            let records = try JSONDecoder().decode([String: Date].self, from: Data(contentsOf: file))
            #expect(records.isEmpty)
        } else if cause != "recreated" && cause != "corrupt" {
            let state = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
            #expect(!state.contains { $0.hasSuffix(".json") })
        }
    }

    @Test(arguments: [true, false])
    func undecodableListFailsAndUnsupportedRuntimeIsNeutral(supported: Bool) async throws {
        let home = try TemporaryHome()
        let check = await ClusterDiagnostics(
            commands: clusterCommands(home, inventory: "[{}]", supported: supported),
            client: DockerAPIClient(transport: nodeTransport(present: []))
        ).run()
        if supported {
            #expect(check.verdict == .failure)
            #expect(check.detail?.contains("configuration") == true)
        } else {
            #expect(check.verdict == .skipped)
            let report = DiagnosticReport(checks: [check], ranAt: .distantPast)
            #expect(DoctorTextRenderer.render(report).hasPrefix("Kubernetes: not supported by this runtime"))
            #expect(DoctorTextRenderer.render(report).contains("/fake/container"))
        }
    }

    @Test func clustersAreIncludedInBothDoctorReports() async throws {
        let home = try TemporaryHome()
        let transport = nodeTransport(present: [])
        let client = DockerAPIClient(transport: transport)
        let diagnostic = ClusterDiagnostics(commands: clusterCommands(home, inventory: "[]"), client: client)
        let runner = DiagnosticRunner(
            client: client,
            probe: RecordingSystemProbe(),
            socketPath: "/fake/socket",
            bridgePath: "/fake/bridge",
            clusterDiagnostics: diagnostic
        )
        let report = await runner.run(checks: [.clusters])
        #expect(CheckID.uiSet.contains(.clusters))
        #expect(CheckID.cliSet.contains(.clusters))
        #expect(report.check(.clusters)?.verdict == .ok)
        #expect(DoctorTextRenderer.render(report) == "Kubernetes: no clusters")
    }

    @Test(arguments: [0, 1, 2])
    func doctorCountsClustersWithNumberAgreement(count: Int) async throws {
        let home = try TemporaryHome()
        let names = (0..<count).map { "node-\($0)" }
        let inventory = "[" + names.map { clusterJSON($0, state: "running") }.joined(separator: ",") + "]"
        let check = await ClusterDiagnostics(
            commands: clusterCommands(home, inventory: inventory),
            client: DockerAPIClient(transport: nodeTransport(present: names)),
            probe: { _, _, _ in .ready }
        ).run()
        #expect(
            check.summary
                == [
                    "Kubernetes: no clusters", "Kubernetes: 1 cluster, 1 running",
                    "Kubernetes: 2 clusters, 2 running",
                ][count])
    }

    @Test func readyClusterWithManagedContextHasADetailLineWithoutWarnings() async throws {
        let home = try TemporaryHome()
        let commands = clusterCommands(home, inventory: "[\(clusterJSON("dev", state: "running"))]")
        let kubeconfig = commands.managedKubeconfig
        try FileManager.default.createDirectory(
            at: kubeconfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "contexts:\n- name: dev\n".write(to: kubeconfig, atomically: true, encoding: .utf8)
        let check = await ClusterDiagnostics(
            commands: commands, client: DockerAPIClient(transport: nodeTransport(present: ["dev"])),
            probe: { _, _, _ in .ready }
        ).run()
        #expect(check.verdict == .ok)
        let report = DiagnosticReport(checks: [check], ranAt: .distantPast)
        #expect(
            DoctorTextRenderer.render(report) == """
                Kubernetes: 1 cluster, 1 running
                dev: Running · API ready · v1 · 1 node · kubeconfig context yes
                """)
    }

    @Test func memoryIncludesRunningNodesOnlyFoundThroughTheLabelFilter() async throws {
        let home = try TemporaryHome()
        let transport = StubDockerTransport(byPath: [
            "/_ping": .success(jsonResponse("OK")),
            "/containers/json?all=1": .success(jsonResponse("[]")),
            DockerAPIClient.clusterNodesPath: .success(
                jsonResponse(
                    #"[{"Id":"n1","Names":["/dev"],"State":"running"},{"Id":"n2","State":"exited"}]"#)),
            DockerAPIClient.runningBuildersPath: .success(jsonResponse("[]")),
            "/containers/n1/json": .success(
                jsonResponse(
                    #"{"Id":"n1","Name":"/dev","State":{"Running":true},"HostConfig":{"Memory":4000000000}}"#)),
        ])
        let client = DockerAPIClient(transport: transport)
        let diagnostic = ClusterDiagnostics(commands: clusterCommands(home, inventory: "[]"), client: client)
        let runner = DiagnosticRunner(
            client: client,
            probe: RecordingSystemProbe(),
            socketPath: "/fake/socket",
            bridgePath: "/fake/bridge",
            hostMemoryBytes: { 16_000_000_000 },
            clusterDiagnostics: diagnostic
        )
        let check = await runner.run(checks: [.memoryCommitment]).check(.memoryCommitment)
        #expect(check?.verdict == .ok)
        #expect(check?.summary.contains("4.0 GB in configured container limits") == true)
        let requests = await transport.paths.compactMap(\.removingPercentEncoding)
        #expect(requests.contains(#"/containers/json?all=1&filters={"label":["com.apple.container.plugin=cluster"]}"#))
        #expect(await !transport.paths.contains("/containers/n2/json"))
    }

    @Test(arguments: [true, false], [true, false])
    func resetOrRefusalNeedsAllNodesAndEvidenceTheAPIAlreadyStarted(allRunning: Bool, created: Bool) async throws {
        let home = try TemporaryHome()
        let record = clusterJSON("dev", state: "running").replacingOccurrences(
            of: #""status":"running""#, with: allRunning ? #""status":"running""# : #""status":"exited""#)
        let commands = clusterCommands(home, inventory: "[\(record)]")
        let transport = nodeTransport(present: ["dev"])
        let diagnosis = ClusterDiagnostics(
            commands: commands, client: DockerAPIClient(transport: transport),
            probe: { _, _, _ in .connectionFailed })
        let beforeStart = await diagnosis.run()
        #expect(beforeStart.detail?.contains("Likely cause:") == false)
        #expect(
            beforeStart.detail?.contains(
                "The API can still be starting if the cluster started in the last minute; else the runtime probably has "
                    + "no Local Network permission. Allow container-runtime-linux in System Settings > Privacy & Security > Local Network."
            ) == allRunning)
        if created {
            try await commands.create(name: "dev", options: [])
        } else {
            try await commands.start(name: "dev")
        }
        let afterStart = await diagnosis.run()
        #expect(
            afterStart.detail?.contains(
                "Likely cause: the runtime has no Local Network permission. Allow container-runtime-linux "
                    + "in System Settings > Privacy & Security > Local Network.") == allRunning)
    }

    @Test(arguments: [false, true])
    func usesPriorProbesWithoutWaitingOrRetryingInAReport(interrupted: Bool) async throws {
        let home = try TemporaryHome()
        let start = ContinuousClock.now
        let offset = Mutex(Duration.zero)
        let probes = Mutex(0)
        let commands = clusterCommands(home, inventory: "[\(clusterJSON("dev", state: "running"))]")
        let diagnostic = ClusterDiagnostics(
            commands: commands,
            client: DockerAPIClient(transport: nodeTransport(present: ["dev"])),
            now: { start + offset.withLock { $0 } },
            probe: { _, _, _ in
                probes.withLock { $0 += 1 }
                return interrupted && offset.withLock({ $0 }) == .seconds(25) ? .notReady : .connectionFailed
            })
        for tick in 0...6 {
            offset.withLock { $0 = .seconds(tick * 5) }
            let check = await diagnostic.run()
            #expect(probes.withLock { $0 } == tick + 1)
            #expect(check.detail?.contains("Likely cause:") == (tick == 6 && !interrupted))
        }
    }

    @Test func aRunningRecordWithAMissingNodeStillGetsOneProbeAndNoPermissionHint() async throws {
        let home = try TemporaryHome()
        let probes = Mutex(0)
        let commands = clusterCommands(home, inventory: "[\(clusterJSON("dev", state: "running"))]")
        let diagnostic = ClusterDiagnostics(
            commands: commands,
            client: DockerAPIClient(transport: nodeTransport(present: [])),
            probe: { _, _, _ in
                probes.withLock { $0 += 1 }
                return .connectionFailed
            })
        let check = await diagnostic.run()
        #expect(probes.withLock { $0 } == 1)
        #expect(check.detail?.contains("Node missing:") == true)
        #expect(check.detail?.contains("Local Network permission") == false)
    }

    @Test func capsTheProbeAtTheReportDeadlineAndSkipsItAfterExpiry() async throws {
        let home = try TemporaryHome()
        let start = ContinuousClock.now
        let offset = Mutex(Duration.zero)
        let limits = Mutex([Duration]())
        let diagnostic = ClusterDiagnostics(
            commands: clusterCommands(home, inventory: "[\(clusterJSON("dev", state: "running"))]"),
            client: DockerAPIClient(transport: nodeTransport(present: ["dev"])),
            now: { start + offset.withLock { $0 } },
            probe: { _, _, limit in
                limits.withLock { $0.append(limit) }
                return .connectionFailed
            })
        let deadline = start + .milliseconds(500)
        let withinBudget = await diagnostic.run(until: deadline)
        #expect(withinBudget.verdict == .warning)
        #expect(limits.withLock { $0 } == [.milliseconds(500)])

        offset.withLock { $0 = .milliseconds(500) }
        let expired = await diagnostic.run(until: deadline)
        #expect(expired.verdict == .indeterminate)
        #expect(limits.withLock { $0 } == [.milliseconds(500)])
    }

    private func clusterCommands(
        _ home: borrowing TemporaryHome, inventory: String, supported: Bool = true, failedCommand: String? = nil
    ) -> ClusterCommands {
        let recorder = ClusterSpawnRecorder { launch in
            if launch.arguments.last == "json" { return .init(status: 0, output: inventory) }
            if launch.arguments.last == "--help" {
                return .init(status: 0, output: supported ? "USAGE: cluster \(launch.arguments[1])" : "USAGE: cluster")
            }
            let failed = launch.arguments.first == "cluster" && launch.arguments.dropFirst().first == failedCommand
            return .init(status: failed ? 1 : 0, output: "fake version")
        }
        return ClusterCommands(
            containerPath: "/fake/container", home: home.url, environment: [:],
            spawn: recorder.spawn, capabilityCache: .init(), lock: .init())
    }

    private func nodeTransport(present: [String]) -> StubDockerTransport {
        let nodes = present.map { #"{"Id":"\#($0)","Names":["/\#($0)"],"State":"running"}"# }
        return StubDockerTransport(byPath: [
            "/_ping": .success(jsonResponse("OK")),
            DockerAPIClient.clusterNodesPath: .success(jsonResponse("[\(nodes.joined(separator: ","))]")),
        ])
    }

    private func clusterJSON(_ name: String, state: String) -> String {
        """
        {"configuration":{"name":"\(name)","creationDate":"2026-11-01T00:00:00Z","kubernetesVersion":"v1",
        "remove":false,"sharedImageStore":false,"nodes":[{"name":"\(name)","roles":["control-plane"]}]},
        "status":{"state":"\(state)","nodes":[{"name":"\(name)","status":"\(state)","ports":["6445->6443"]}]}}
        """
    }
}
