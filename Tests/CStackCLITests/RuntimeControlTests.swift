import Foundation
import Synchronization
import Testing

@testable import CStackCLI
@testable import ContainerStackCore

@MainActor
struct RuntimeControlTests {
    @Test func failedSystemStopLeavesNoManualIntentAndDoctorWarns() async throws {
        let fake = FakeRuntimeControl()
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let isStopped = Mutex(false)
        let commands = ClusterCommands(
            containerPath: fake.configuration.containerPath, home: home, environment: [:],
            spawn: { launch in
                if launch.arguments.last == "--help" {
                    return .init(status: 0, output: "USAGE: cluster \(launch.arguments[1])")
                }
                switch Array(launch.arguments.prefix(2)) {
                case ["cluster", "list"]:
                    let state = isStopped.withLock { $0 } ? "stopped" : "running"
                    return .init(
                        status: 0,
                        output: """
                            [{"configuration":{"name":"dev","creationDate":"2026-11-01T00:00:00Z",
                            "kubernetesVersion":"v1","remove":false,"sharedImageStore":false,
                            "nodes":[{"name":"dev","roles":["control-plane"]}]},
                            "status":{"state":"\(state)","nodes":[{"name":"dev","status":"\(state)"}]}}]
                            """)
                case ["cluster", "stop"]: return .init(status: 1, output: "")
                default: return .init(status: 0, output: "")
                }
            }, capabilityCache: .init(), lock: .init())
        try commands.prepareKubeconfig()
        try "contexts:\n- name: dev\n".write(to: commands.managedKubeconfig, atomically: true, encoding: .utf8)
        fake.clusters = ClusterRuntimeLifecycle(commands: commands)
        fake.systemStop = {
            isStopped.withLock { $0 = true }
            return "system stop failed"
        }
        let invocation = CStackInvocation(arguments: ["runtime", "restart", "--yes"])
        await #expect(throws: (any Error).self) {
            try await fake.cli.run(invocation, configuration: fake.configuration)
        }
        #expect(fake.events.contains("dev: left to system stop\n"))
        #expect(fake.events.contains("system stop"))
        #expect(commands.userStops.read().isEmpty)
        let diagnosis = await ClusterDiagnostics(
            commands: commands, client: DockerAPIClient(transport: StoppedClusterNodes())
        ).run()
        #expect(diagnosis.verdict == .warning)
        #expect(diagnosis.detail?.contains("cstack cluster start dev") == true)
    }

    @Test(arguments: ["stopped", "failed", "timed out", "unsupported"], [true, false])
    func unavailableClusterInventoryDoesNotBlockRuntimeRestart(kind: String, terminal: Bool) async throws {
        let fake = FakeRuntimeControl()
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let managed = home.appending(path: ".containerstack/kubeconfig")
        try FileManager.default.createDirectory(
            at: managed.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("contexts:\n- name: dev\n  context:\n    cluster: dev\n".utf8).write(to: managed)
        let calls = Mutex([[String]]())
        let commands = ClusterCommands(
            containerPath: fake.configuration.containerPath, home: home, environment: [:],
            spawn: { launch in
                calls.withLock { $0.append(launch.arguments) }
                if launch.arguments == ["system", "status"] {
                    switch kind {
                    case "stopped": return .init(status: 1, output: "apiserver is not running")
                    case "failed": return .init(status: 1, output: "", errorOutput: "transport failure")
                    case "timed out":
                        throw ProcessRunnerError.timedOut(executablePath: launch.executablePath, seconds: 10)
                    default: break
                    }
                }
                return .init(status: 0, output: "USAGE: cluster")
            }, capabilityCache: .init(), lock: .init())
        fake.clusters = ClusterRuntimeLifecycle(commands: commands)
        var cli = fake.cli
        if terminal {
            cli.readConfirmation = {
                Issue.record("Restart asked for confirmation")
                return false
            }
        }
        #expect(try await cli.run(.init(arguments: ["runtime", "restart"]), configuration: fake.configuration) == 0)
        #expect(calls.withLock { $0.filter { $0 == ["system", "status"] }.count } == 1)
        #expect(!calls.withLock { $0.contains { $0.contains("list") } })
        #expect(
            fake.events.contains("cluster inventory unknown: running clusters may have been stopped\n")
                == ["failed", "timed out"].contains(kind))
        #expect(fake.events.contains("system stop"))
    }

    @Test(arguments: [true, false])
    func restartFromAPipeRequiresYesAndReportsClustersBeforeSystemStop(yes: Bool) async throws {
        let fake = FakeRuntimeControl()
        let invocation = CStackInvocation(arguments: ["runtime", "restart"] + (yes ? ["--yes"] : []))
        let status = try await fake.cli.run(invocation, configuration: fake.configuration)
        #expect(status == (yes ? 0 : 1))
        if yes {
            #expect(
                fake.events == [
                    "clusters", "dev: stopped in order\n",
                    "bridge stop", "stop --all --time 5", "system stop", "system start --enable-kernel-install",
                    "bridge start", "Runtime restarted. Check with: cstack doctor\n",
                ])
        } else {
            #expect(fake.events == ["preflight", "Clusters dev stop and stay stopped.\n"])
        }
    }

    @Test func startUsesTheBundledRuntimeBeforeTheBridge() async throws {
        let fake = FakeRuntimeControl()
        let root = "/Applications/Container Stack.app/Contents/Resources/container"
        let config = RuntimeProcessConfiguration(
            containerPath: root + "/bin/container", socktainerPath: "/bridge", containerInstallRoot: root)
        let start = CStackInvocation(arguments: ["runtime", "start"])
        #expect(try await fake.cli.run(start, configuration: config) == 0)
        #expect(
            fake.events.prefix(2) == ["system start --enable-kernel-install --install-root \(root)", "bridge start"])
    }

    @Test func startDoesNotRewriteAnOlderServersLaunchPlist() async throws {
        let fake = FakeRuntimeControl()
        var cli = fake.cli
        cli.systemStatus = { "status running\nserver.version 1.7.1" }
        let config = RuntimeProcessConfiguration(
            containerPath: "/app/bin/container", socktainerPath: "/bridge", containerInstallRoot: "/app")
        #expect(try await cli.run(.init(arguments: ["runtime", "start"]), configuration: config) == 1)
        #expect(fake.events.count == 1)
        #expect(fake.events.first?.contains("1.7.1") == true)
    }

    @Test(arguments: ["", "status running", "status running\nserver.version 1.8.0"])
    func uncertainServerDoesNotStartOrRewriteThePlist(status: String) async throws {
        let fake = FakeRuntimeControl()
        var cli = fake.cli
        cli.systemStatus = { status }
        let config = RuntimeProcessConfiguration(
            containerPath: "/app/bin/container", socktainerPath: "/bridge", containerInstallRoot: "/app")
        #expect(try await cli.run(.init(arguments: ["runtime", "start"]), configuration: config) == 1)
        #expect(fake.events.count == 1)
        #expect(fake.events.first?.contains("Could not verify") == true)
    }

    @Test func inventoryChangeAbortsBeforeSystemStop() async throws {
        let fake = FakeRuntimeControl()
        var cli = fake.cli
        cli.readConfirmation = { true }
        cli.stopClusters = { _ in nil }
        await #expect(throws: (any Error).self) {
            try await cli.run(.init(arguments: ["runtime", "restart"]), configuration: fake.configuration)
        }
        #expect(!fake.events.contains("bridge stop"))
        #expect(!fake.events.contains("system stop"))
    }

    @Test func stopFromAPipeOnlyStopsTheBridge() async throws {
        let fake = FakeRuntimeControl()
        let invocation = CStackInvocation(arguments: ["runtime", "stop"])
        #expect(try await fake.cli.run(invocation, configuration: fake.configuration) == 0)
        #expect(fake.events == ["bridge stop", "Docker bridge stopped. Apple Container is still running.\n"])
    }

    @Test(arguments: [(true, true), (true, false), (false, false)])
    func interactiveRestartOffersOnlyAfterBridgeIsReady(accept: Bool, apiReady: Bool) async throws {
        let fake = FakeRuntimeControl()
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let stopped = Mutex(false)
        let starts = Mutex(0)
        let commands = ClusterCommands(
            containerPath: fake.configuration.containerPath, home: home, environment: [:],
            spawn: { launch in
                if launch.arguments.last == "--help" {
                    return .init(status: 0, output: "USAGE: cluster \(launch.arguments[1])")
                }
                if launch.arguments.last == "json" {
                    let state = stopped.withLock { $0 } ? "stopped" : "running"
                    return .init(
                        status: 0,
                        output: """
                            [{"configuration":{"name":"dev","creationDate":"2026-11-01T00:00:00Z",
                            "kubernetesVersion":"v1","remove":false,"sharedImageStore":false,
                            "nodes":[{"name":"dev","roles":["control-plane"]}]},
                            "status":{"state":"\(state)","nodes":[{"name":"dev","status":"\(state)"}]}}]
                            """)
                }
                if launch.arguments.contains("stop") { stopped.withLock { $0 = true } }
                if launch.arguments.contains("start") {
                    starts.withLock { $0 += 1 }
                    stopped.withLock { $0 = false }
                }
                return .init(status: 0, output: "v1")
            }, capabilityCache: .init(), lock: .init())
        fake.clusters = ClusterRuntimeLifecycle(commands: commands)
        var cli = fake.cli
        var prompts = 0
        cli.readConfirmation = {
            prompts += 1
            if prompts == 1 { return true }
            #expect(fake.events.contains("ready"))
            return accept
        }
        cli.waitForBridge = {
            #expect(fake.events.contains("bridge start"))
            fake.events.append("ready")
            return true
        }
        let apiChecks = Mutex([String]())
        let preparation = await cli.preflight()
        preparation.recovery?.checkAPI = { cluster, _ in
            apiChecks.withLock { $0.append(cluster.name) }
            return apiReady ? .ready : .timedOut
        }
        cli.preflight = { preparation }
        let invocation = CStackInvocation(arguments: ["runtime", "restart"])
        let status = try await cli.run(invocation, configuration: fake.configuration)
        #expect(status == (accept && !apiReady ? 1 : 0))
        #expect(prompts == 2)
        #expect(starts.withLock { $0 } == (accept ? 1 : 0))
        #expect(apiChecks.withLock { $0 } == (accept ? ["dev"] : []))
        #expect(fake.events.contains { $0.hasPrefix("Runtime restarted") } == (status == 0))
    }

    @Test func terminalPromptDefaultsToNo() async throws {
        let fake = FakeRuntimeControl()
        var cli = fake.cli
        cli.readConfirmation = { false }
        let invocation = CStackInvocation(arguments: ["runtime", "restart"])
        #expect(try await cli.run(invocation, configuration: fake.configuration) == 1)
        #expect(fake.events == ["preflight", "Clusters dev stop and stay stopped. [y/N] "])
    }
}

@MainActor
private final class FakeRuntimeControl {
    let configuration = RuntimeProcessConfiguration(containerPath: "/fake/\(UUID())", socktainerPath: "/fake/bridge")
    var events: [String] = []
    var clusters: ClusterRuntimeLifecycle?
    var systemStop: () -> String? = { nil }

    var cli: RuntimeCLI {
        RuntimeCLI(
            preflight: {
                self.events.append("preflight")
                if let clusters = self.clusters { return await clusters.preflight() }
                return .inspect(question: "Clusters dev stop and stay stopped.")
            },
            stopClusters: { preparation in
                self.events.append("clusters")
                if let clusters = self.clusters { return await clusters.stopClusters(preflight: preparation) }
                return ["dev: stopped in order"]
            },
            runStep: { step in
                switch step {
                case .stopClusters: Issue.record("The cluster step is advisory")
                case .run(_, let arguments):
                    self.events.append(arguments.joined(separator: " "))
                    if arguments == ["system", "stop"] { return self.systemStop() }
                case .stopBridge: self.events.append("bridge stop")
                case .startBridge: self.events.append("bridge start")
                case .kickstartAgent: Issue.record("The fake has no agent")
                case .stopContainers(_, let grace):
                    self.events.append(
                        RuntimeControlStep.stopContainersArguments(graceSeconds: grace).joined(separator: " "))
                }
                return nil
            },
            systemStatus: { "apiserver is not running" },
            agentRegistered: { false },
            write: { self.events.append($0) },
            writeError: { self.events.append($0) },
            readConfirmation: nil
        )
    }
}

private struct StoppedClusterNodes: DockerAPITransport {
    func send(request: Data) async throws -> Data {
        let body = #"[{"Id":"dev","Names":["/dev"],"State":"exited"}]"#
        return Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
}
