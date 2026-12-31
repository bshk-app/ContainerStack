import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp
@testable import ContainerStackCore

@MainActor
struct DashboardRowProjectionTests {
    private let root = URL(filePath: "/fixture/runtime")
    private let missingNetwork = String(repeating: "84be64d5", count: 8)

    @Test(arguments: [
        ResourceDashboardFixture.first, .second, .other, .idle, .helpers, .unavailableHelper,
    ])
    func fixtureRowsMatchProductionProjection(frame: ResourceDashboardFixture) async throws {
        let expected = frame.state
        let disk = try await stoppedDisk()
        let startup = frame == .first || frame == .second
        let transport = DashboardIntegrationTransport()
        let subject = try model(frame: frame, disk: disk, transport: transport)
        defer {
            if startup {
                subject.setVisible(false, probe: {}, latestStatus: { nil })
                Task {
                    await transport.gates.release("stats")
                    await transport.gates.release("list")
                }
            }
        }
        if startup {
            try await prepareStartup(subject, transport: transport, expected: expected, firstSample: frame == .second)
        }
        let actual = subject.presentation(runtime: .running)
        if frame == .other {
            checkRows(
                expected.running.filter { $0.stats == .unmatched },
                against: actual.running.filter { $0.stats == .unmatched })
        } else {
            checkRows(expected.running, against: actual.running)
        }
        checkRows(expected.stopped, against: actual.stopped)
    }

    private func prepareStartup(
        _ model: DashboardMetricsModel, transport: DashboardIntegrationTransport,
        expected: ResourceDashboardState, firstSample: Bool
    ) async throws {
        let expectedVMs = Dictionary(
            uniqueKeysWithValues: leaves(expected.running).compactMap { row in
                row.id.hasPrefix("container:") ? (String(row.id.dropFirst("container:".count)), row) : nil
            })
        await transport.gates.hold("stats")
        await transport.gates.hold("list")
        for vm in model.targets {
            let inspect: DashboardIntegrationTransport.InspectReply
            switch expectedVMs[vm.target.expectedDockerID]?.size {
            case .known(let bytes): inspect = .limit(bytes)
            default: inspect = .notFound
            }
            await transport.setInspectReplies([inspect], for: vm.target.requestName)
        }
        let status = DashboardIntegrationStatus()
        let now = model.sources.now
        let builders = model.builders
        model.setRuntime(.init(state: .running, executable: "/fixture/container"))
        model.setBuilders(builders)
        model.setVisible(true, probe: { await status.probe(at: now()) }, latestStatus: { await status.latest })
        await awaitDashboardValue { model.hasCurrentHost && model.sizes.count == model.targets.count }
        if firstSample {
            let measurements = try Dictionary(
                uniqueKeysWithValues: model.targets.map { vm in
                    let bytes = expectedVMs[vm.target.expectedDockerID]?.used?.bytes ?? 0
                    return (
                        vm,
                        DashboardMeasurement(
                            stats: try stats(id: vm.target.expectedDockerID, usage: bytes),
                            rates: .unavailable, retryAt: nil)
                    )
                })
            model.publishRound(.init(id: UUID(), runtime: "", measurements: measurements, history: []))
        }
    }

    private func stats(id: String, usage: Int64) throws -> DashboardStats {
        try JSONDecoder().decode(
            DashboardStats.self,
            from: Data(
                #"""
                {"id":"\#(id)","read":"2026-12-30T00:00:00.000000000Z",
                 "memory_stats":{"usage":\#(usage),"stats":{"file":0}}}
                """#.utf8))
    }

    private func leaves(_ rows: [ResourceDashboardRow]) -> [ResourceDashboardRow] {
        rows.flatMap { $0.children.isEmpty ? [$0] : leaves($0.children) }
    }

    private func stoppedDisk() async throws -> DashboardDiskCoordinator {
        let payload = #"""
            {"LayersSize":0,"Containers":[
              {"Id":"cp-stub-1","SizeRw":3600000000},{"Id":"app-db","SizeRw":753000000},
              {"Id":"letai-dev-postgres","SizeRw":743000000},{"Id":"cpqueue-pg","SizeRw":546000000},
              {"Id":"buildx_buildkit_containerstack","SizeRw":482000000},{"Id":"shared-off","SizeRw":440000000}],
             "Volumes":[]}
            """#
        let usage = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(payload.utf8))
        let disk = DashboardDiskCoordinator { usage }
        disk.setRuntime(epoch: 0, reachable: true, root: root)
        disk.setVisible(true)
        for list in DashboardDiskCoordinator.List.allCases { disk.publish(list, ids: [], epoch: 0) }
        await disk.waitForRead()
        #expect(disk.snapshot != nil)
        disk.setVisible(false)
        return disk
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func helperTableFromProductionShowsStackLoneAndUnresolvedNetwork(scheme: ColorScheme) async throws {
        let subject = try model(frame: .helpers, withUnresolvedNetwork: true)
        let state = subject.presentation(runtime: .running)
        #expect(
            state.running.map(\.target) == [
                .stack("app"), .stack("cp-stub-e2e"), .network("zz-alpha"), .network("proxy"), .network(missingNetwork),
            ])
        let stack = try #require(state.running.first { $0.target == .stack("cp-stub-e2e") })
        #expect(stack.subtitle == "Stack · 0 of 7 containers running")
        #expect(stack.held?.bytes == 276_824_064)
        #expect(stack.children.first?.name == "DNS helper")
        #expect(stack.children.first?.subtitle == "cp-stub-e2e_default")
        #expect(stack.children.first?.stop == .compose)
        #expect(state.running.first { $0.target == .network("proxy") }?.name == "proxy")
        #expect(state.running.first { $0.target == .network(missingNetwork) }?.subtitle == missingNetwork)

        try await captureDashboardReviewRender(
            ResourceDashboardView(state: state, search: "", activate: { _ in }),
            named: "helpers-stack-lone-unresolved", width: 792, scheme: scheme)
    }

    @Test func unreadableStackHelpersCountByVMIdentity() throws {
        let subject = try model(frame: .busy, helpersHaveBytes: false)
        let memory = try #require(subject.presentation(runtime: .running).budgets?.memory)
        #expect(memory.missing == ["DNS helper · analytics_default", "DNS helper · shop_default"])
        #expect(DashboardUncountedVMs(names: memory.missing).detail == "2 VMs are not counted")
    }

    @Test func imageSubtitleTruncatesInTheMiddleOnlyForContainerImages() throws {
        let subject = try model(frame: .busy)
        let running = subject.presentation(runtime: .running).running
        let standalone = try #require(running.first { $0.target == .container("standalone") })
        #expect(standalone.subtitle == "alpine:3.20")
        #expect(standalone.subtitleIsImage)
        for group in [ResourceDashboardTarget.stack("shop"), .cluster("dev")] {
            let children = try #require(running.first { $0.target == group }?.children)
            let containers = children.filter { $0.stats != .helper }
            #expect(!containers.isEmpty)
            #expect(containers.allSatisfy { $0.subtitle == nil && !$0.subtitleIsImage })
        }
    }

    @Test(arguments: [false, true])
    func clusterRowsWithoutRunningVMsDoNotShowMeasuring(noMatchingNodes: Bool) throws {
        let subject = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let nodes = try noMatchingNodes ? [] : [container("leader"), container("worker", running: false)]
        subject.setInventory(
            .init(
                containers: [], networks: [], clusters: [try cluster(name: "dev", nodes: ["leader", "worker"])],
                nodes: nodes))
        subject.setBuilders([])
        let state = subject.presentation(runtime: .running)
        let cluster = try #require(state.running.first { $0.target == .cluster("dev") })
        let row =
            noMatchingNodes
            ? cluster : try #require(cluster.children.first { $0.target == .node(cluster: "dev", name: "worker") })
        #expect(row.cpuText == "—")
        #expect(row.displayedCPU == nil)
        if !noMatchingNodes {
            #expect(
                cluster.children.first { $0.target == .node(cluster: "dev", name: "leader") }?.cpuText == "Measuring")
        }
    }

    @Test(arguments: [false, true])
    func imageSearchFindsAndOpensTheParentWithoutAddingASubtitle(node: Bool) async throws {
        let subject = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let image = "search-image-tag:3.20"
        let worker = try container(
            "worker", labels: node ? [:] : ["com.docker.compose.project": "demo"], image: image)
        subject.setInventory(
            .init(
                containers: node ? [] : [worker], networks: [],
                clusters: node ? [try cluster(name: "dev", nodes: ["worker"])] : [],
                nodes: node ? [worker] : []))
        subject.setBuilders([])
        let state = subject.presentation(runtime: .running)
        let filtered = state.filtered(state.running, search: image)
        #expect(filtered.map(\.target) == [node ? .cluster("dev") : .stack("demo")])
        let parent = try #require(filtered.first)
        #expect(parent.expanded)
        let child = try #require(parent.children.first)
        #expect(child.name == "worker")
        #expect(child.subtitle == nil)
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        #expect(!child.help(columns: columns).contains(image))
        let table = ResourceDashboardTable(rows: filtered, columns: columns, searchActive: true, activate: { _ in })
        let bitmap = try await renderOffscreen(table.frame(width: 744), scheme: .light)
        #expect(try await dashboardDrawsText(image, in: bitmap) == false)
    }

    @Test(arguments: [false, true])
    func stoppedTableSearchKeepsAGroupWithAMatchingMemberImage(node: Bool) throws {
        let subject = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let image = "stopped-member-image:3.20"
        let member = try container(
            "member", running: false, labels: node ? [:] : ["com.docker.compose.project": "demo"], image: image)
        let clusters = node ? [try cluster(name: "demo", nodes: ["member"])] : []
        subject.setInventory(
            .init(containers: node ? [] : [member], networks: [], clusters: clusters, nodes: node ? [member] : []))
        subject.setBuilders([])
        subject.setHost(.init(root: root, held: [:], helpers: [], complete: true, missing: []))
        let state = subject.presentation(runtime: .running)
        let matches = try #require(state.stoppedRowsForTable(search: image))
        #expect(matches.map(\.target) == [node ? .cluster("demo") : .stack("demo")])
        let parent = try #require(matches.first)
        #expect(parent.children.isEmpty)
        #expect(!parent.help(columns: ResourceDashboardColumns.stopped).contains(image))
    }

    @Test(arguments: [792, 1192])
    func helperOnlyStripDrawsItsCompleteExplanation(width: Int) async throws {
        let expected = DashboardCopy.helperExplanation + " Their CPU use is not reported."
        let states = try [ResourceDashboardFixture.helpers, .idle, .busy].map {
            try model(frame: $0).presentation(runtime: .running)
        }
        let helpers = try #require(states.first)
        #expect(helpers.sections.contains(.helpers))
        #expect(helpers.strip?.detail == expected)
        #expect(states.dropFirst().allSatisfy { $0.strip?.detail?.contains(DashboardCopy.helperExplanation) != true })
        let view = ResourceDashboardView(state: helpers, search: "", activate: { _ in })
        let bitmap = try await renderOffscreen(view, scheme: .light, size: CGSize(width: width, height: 680))
        #expect(try await dashboardDrawsText(DashboardCopy.helperExplanation, in: bitmap, fontSize: 13))
        #expect(try await dashboardDrawsText("Their CPU use is not reported.", in: bitmap, fontSize: 13))
        for scheme in [ColorScheme.light, .dark] {
            try await captureDashboardReviewRender(view, named: "helper-explanation", width: width, scheme: scheme)
        }
    }

    @Test func clusterAndNodeNetworkTextChangesOnlyAfterTheirFirstCPUValue() throws {
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let worker = try container("worker")
        model.setInventory(
            .init(
                containers: [], networks: [], clusters: [try cluster(name: "dev", nodes: ["worker"])],
                nodes: [worker]))
        model.setBuilders([])
        let vm = try #require(model.targets.first)
        let sample = try stats(id: worker.id, usage: 128)
        for baseline in [true, false] {
            var rates = DashboardRates.unavailable
            if !baseline { rates.cpuCores = 0.39 }
            model.publishRound(
                .init(
                    id: UUID(), runtime: "",
                    measurements: [
                        vm: .init(stats: sample, rates: rates, retryAt: nil)
                    ], history: []))
            let parent = try #require(model.presentation(runtime: .running).running.first)
            let node = try #require(parent.children.first)
            for row in [parent, node] {
                #expect(row.networkUnmeasured)
                #expect(row.transferText(.network) == (baseline ? "—" : "Not measured"))
            }
        }
    }

    @Test(arguments: [
        (1, "1 DNS helper VM still has unavailable held memory."),
        (3, "3 DNS helper VMs still have unavailable held memory."),
    ])
    func helperTitleAgreesWithTheCountWhenHeldMemoryIsUnavailable(count: Int, expected: String) {
        #expect(DashboardCopy.helpers(count, held: nil).title == "No containers are running. " + expected)
    }

    @Test func firstTwoSamplesKeepDistinctRatesOnTheContainerAndItsStack() async throws {
        let clock = DashboardIntegrationClock()
        let first = clock.now
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let worker = try container("worker", labels: ["com.docker.compose.project": "demo"])
        model.setInventory(.init(containers: [worker]))
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { _ in
                let later = clock.now - first >= .seconds(5)
                let seconds = later ? "05" : "00"
                let data = Data(
                    """
                    {"id":"worker","read":"2026-12-30T00:00:\(seconds).000000000Z",
                     "cpu_stats":{"cpu_usage":{"total_usage":\(later ? 8_000_000_000 : 1_000_000_000)}},
                     "memory_stats":{"usage":1048576,"stats":{"file":0}},
                     "networks":{"eth0":{"rx_bytes":\(later ? 12_100 : 100),"tx_bytes":\(later ? 8_200 : 200)}},
                     "blkio_stats":{"io_service_bytes_recursive":[
                       {"op":"Read","value":\(later ? 10_400 : 400)},{"op":"Write","value":\(later ? 5_300 : 300)}]}}
                    """.utf8)
                return try JSONDecoder().decode(DashboardStats.self, from: data)
            })
        await sampler.configure(runtime: "fixture", visible: true, targets: model.targets)
        model.publishRound(try #require(await sampler.sample()))
        #expect(model.presentation(runtime: .running).running.first?.cpuText == "Measuring")
        await clock.advance(5)
        model.publishRound(try #require(await sampler.sample()))
        let stack = try #require(model.presentation(runtime: .running).running.first)
        let child = try #require(stack.children.first)
        #expect(stack.target == .stack("demo"))
        #expect(child.target == .container("worker"))
        for row in [stack, child] {
            #expect(row.cpuText == "1.40")
            #expect(row.transferText(.network) == "4 kB/s")
            #expect(row.transferText(.io) == "3 kB/s")
        }
    }

    private func checkRows(_ expected: [ResourceDashboardRow], against actual: [ResourceDashboardRow]) {
        #expect(expected.map(\.id) == actual.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: actual.map { ($0.id, $0) })
        let columns = ResourceDashboardColumns.running(held: true, width: 1144)
        for row in expected {
            guard let match = byID[row.id] else {
                Issue.record("Missing row: \(row.id)")
                continue
            }
            #expect(row.target == match.target)
            #expect(row.name == match.name)
            #expect(row.subtitle == match.subtitle)
            #expect(row.subtitleIsImage == match.subtitleIsImage)
            #expect(row.icon == match.icon)
            #expect(row.stop == match.stop)
            #expect(row.contents == match.contents)
            #expect(row.stats == match.stats)
            #expect(row.cpuText == match.cpuText)
            #expect(row.networkUnmeasured == match.networkUnmeasured)
            #expect(row.transferText(.network) == match.transferText(.network))
            #expect(row.transferText(.io) == match.transferText(.io))
            #expect(row.heldText == match.heldText)
            #expect(row.memoryText == match.memoryText)
            #expect(row.help(columns: columns) == match.help(columns: columns))
            checkRows(row.children, against: match.children)
        }
    }

    private func model(
        frame: ResourceDashboardFixture, withUnresolvedNetwork: Bool = false, helpersHaveBytes: Bool = true,
        disk: DashboardDiskCoordinator? = nil, transport: DashboardIntegrationTransport? = nil
    ) throws -> DashboardMetricsModel {
        let startup = frame == .first || frame == .second
        let busy = frame == .busy || frame == .other || startup
        let containers = try busy ? busyContainers() : stoppedContainers()
        let nodes =
            try busy
            ? ["dev-control-plane", "dev-worker", "dev-worker2"].map {
                try container($0)
            } : [container("demo-worker", running: false)]
        let cluster =
            try busy
            ? self.cluster(name: "dev", nodes: nodes.map(\.name)) : self.cluster(name: "demo", nodes: ["demo-worker"])
        let records =
            busy
            ? [("shop_default", "shop", 262), ("analytics_default", "analytics", 258)]
            : [("cp-stub-e2e_default", "cp-stub-e2e", 264), ("app_default", "app", 259)]
        let withHelpers = frame != .idle
        var networks = try records.map { try network($0.0, owner: $0.1) }
        var helpers = records.map { bundle($0.0, mb: helpersHaveBytes ? $0.2 : nil) }
        if helpersHaveBytes && frame != .unavailableHelper {
            networks.append(try network("proxy"))
            helpers.append(bundle("proxy", mb: 271))
        }
        if withUnresolvedNetwork {
            networks.append(try network("zz-alpha", name: "Alpha"))
            helpers.append(bundle("zz-alpha", mb: 200))
        }
        if frame == .unavailableHelper || withUnresolvedNetwork {
            helpers.append(bundle(missingNetwork, mb: withUnresolvedNetwork ? 245 : nil))
        }
        if startup {
            helpers.append(.init(name: "socktainer-dns-pending", metadata: nil, running: true, heldBytes: 64))
        }
        let host = DashboardHostMetrics(
            root: root, held: hostHeld(frame: frame, containers: containers + nodes),
            helpers: withHelpers ? helpers : [], complete: true,
            missing: withHelpers ? helpers.filter { $0.heldBytes == nil }.map(\.name) : [])
        let clock = DashboardIntegrationClock()
        let model = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { _, _ in host }, capacity: { _ in nil }), coordinator: disk)
        model.setInventory(
            .init(
                containers: containers, networks: networks, images: [], volumes: [],
                clusters: [cluster], nodes: nodes))
        model.setBuilders([try container("buildkit", running: busy)])
        model.setHost(host)
        return model
    }

    private func hostHeld(frame: ResourceDashboardFixture, containers: [DockerContainerSummary])
        -> [String: DashboardHeldVM]
    {
        var held = Dictionary(
            uniqueKeysWithValues: containers.filter { $0.isRunning && !$0.isSession }.map {
                ($0.name, DashboardHeldVM(bytes: 64))
            })
        if frame == .busy || frame == .other || frame == .first || frame == .second {
            held["buildkit"] = .init(bytes: 64)
        }
        if frame == .other { held["old-test"] = .init(bytes: 690 * 1024 * 1024) }
        for row in leaves(frame.state.running) where row.id.hasPrefix("container:") {
            guard let bytes = row.held?.bytes else { continue }
            held[String(row.id.dropFirst("container:".count))] = .init(bytes: UInt64(bytes))
        }
        return held
    }

    private func busyContainers() throws -> [DockerContainerSummary] {
        let shop = try ["api", "web", "worker", "postgres", "redis"].map {
            try container($0, labels: ["com.docker.compose.project": "shop"])
        }
        let analytics = try ["clickhouse", "collector", "grafana"].map {
            try container($0, labels: ["com.docker.compose.project": "analytics"])
        }
        let parent = try container("mcp-catalog", labels: ["containerstack.shared.group": "mcp-catalog"])
        let sessions = try (1...3).map {
            try container(
                "session-\($0)",
                labels: ["containerstack.session.group": "mcp-catalog", "containerstack.session.container": parent.id])
        }
        return shop + analytics + [
            parent, try container("buildx_buildkit_containerstack"), try container("standalone"),
        ] + sessions
    }

    private func stoppedContainers() throws -> [DockerContainerSummary] {
        let shop = try (1...7).map {
            try container("cp-stub-\($0)", running: false, labels: ["com.docker.compose.project": "cp-stub-e2e"])
        }
        let app = try container("app-db", running: false, labels: ["com.docker.compose.project": "app"])
        let postgres = try container("letai-dev-postgres", running: false, image: "pgvector:0.8.1-pg18-trixie")
        let queue = try container("cpqueue-pg", running: false, image: "postgres:18-alpine")
        let shared = try container("shared-off", running: false, labels: ["containerstack.shared.group": "shared-off"])
        return shop + [app, postgres, queue, shared, try container("buildx_buildkit_containerstack", running: false)]
    }

    private func container(
        _ name: String, running: Bool = true, labels: [String: String] = [:], image: String = "alpine:3.20"
    ) throws -> DockerContainerSummary {
        var payload: [String: Any] = [
            "Id": name, "Names": ["/\(name)"], "State": running ? "running" : "exited", "Labels": labels,
        ]
        payload["Image"] = image
        return try JSONDecoder().decode(
            DockerContainerSummary.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func network(_ id: String, name: String? = nil, owner: String? = nil) throws -> DockerNetworkSummary {
        let payload: [String: Any] = [
            "Id": id, "Name": name ?? id, "Labels": owner.map { ["com.docker.compose.project": $0] } ?? [:],
        ]
        return try JSONDecoder().decode(
            DockerNetworkSummary.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func bundle(_ id: String, mb: Int?) -> DashboardHelperBundle {
        .init(
            name: "socktainer-dns-\(id)", metadata: .init(networkID: id), running: true,
            heldBytes: mb.map { UInt64($0) * 1024 * 1024 })
    }

    private func cluster(name: String, nodes: [String]) throws -> KubernetesCluster {
        let payload: [String: Any] = [
            "configuration": [
                "name": name, "kubernetesVersion": "v1.35.5", "remove": false, "sharedImageStore": false,
                "creationDate": "2026-12-28T00:00:00Z",
                "nodes": nodes.map { ["name": $0, "roles": ["worker"]] },
            ],
            "status": [
                "state": name == "dev" ? "running" : "stopped",
                "nodes": nodes.map { ["name": $0, "status": name == "dev" ? "running" : "stopped"] },
            ],
        ]
        return try #require(KubernetesCluster.decodeList(JSONSerialization.data(withJSONObject: [payload])).first)
    }
}

@MainActor
func captureDashboardReviewRender(
    _ view: some View, named name: String, width: Int, scheme: ColorScheme = .light
) async throws {
    guard let directory = ProcessInfo.processInfo.environment["WIRED_DASHBOARD_RENDER_DIR"] else { return }
    let bitmap = try await renderOffscreen(view, scheme: scheme, size: CGSize(width: width, height: 680))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let folder = URL(filePath: directory, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let appearance = scheme == .dark ? "dark" : "light"
    try png.write(to: folder.appending(path: "\(name)-\(appearance)-\(width).png"))
}
