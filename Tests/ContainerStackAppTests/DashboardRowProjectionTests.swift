import AppKit
import ContainerStackCore
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardRowProjectionTests {
    private let root = URL(filePath: "/fixture/runtime")
    private let missingNetwork = String(repeating: "84be64d5", count: 8)

    @Test(arguments: [
        ResourceDashboardFixture.busy, .other, .idle, .helpers, .unavailableHelper,
    ])
    func fixtureRowsMatchProductionProjection(frame: ResourceDashboardFixture) throws {
        let expected = frame.state
        let actual = try model(frame: frame).presentation(runtime: .running)
        checkRows(expected.running, against: actual.running)
        checkRows(expected.stopped, against: actual.stopped)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func helperTableFromProductionShowsStackLoneAndUnresolvedNetwork(scheme: ColorScheme) throws {
        let subject = try model(frame: .helpers, withUnresolvedNetwork: true)
        let state = subject.presentation(runtime: .running)
        let stack = try #require(state.running.first { $0.target == .stack("cp-stub-e2e") })
        #expect(stack.subtitle == "Stack · 0 of 7 containers running")
        #expect(stack.held?.bytes == 276_824_064)
        #expect(stack.children.first?.name == "DNS helper")
        #expect(stack.children.first?.stop == .compose)
        #expect(state.running.first { $0.target == .network("proxy") }?.name == "proxy")
        #expect(state.running.first { $0.target == .network(missingNetwork) }?.subtitle == missingNetwork)

        try captureDashboardReviewRender(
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
        let child = try #require(running.first { $0.target == .stack("shop") }?.children.first)
        #expect(child.subtitleIsImage)
        #expect(running.first { $0.target == .stack("shop") }?.subtitleIsImage == false)
    }

    private func checkRows(_ expected: [ResourceDashboardRow], against actual: [ResourceDashboardRow]) {
        #expect(expected.count == actual.count)
        for row in expected {
            guard let match = actual.first(where: { $0.target == row.target }) else {
                Issue.record("Missing row: \(row.name)")
                continue
            }
            #expect(row.name == match.name)
            #expect(row.subtitle == match.subtitle)
            #expect(row.icon == match.icon)
            #expect(row.stop == match.stop)
            #expect(row.contents == match.contents)
            checkRows(row.children, against: match.children)
        }
    }

    private func model(
        frame: ResourceDashboardFixture, withUnresolvedNetwork: Bool = false, helpersHaveBytes: Bool = true
    ) throws -> DashboardMetricsModel {
        let busy = frame == .busy || frame == .other
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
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
        let projectedRecords = withUnresolvedNetwork ? records.prefix(1) : records[...]
        var networks = try projectedRecords.map { try network($0.0, owner: $0.1) }
        var helpers = projectedRecords.map { bundle($0.0, mb: helpersHaveBytes ? $0.2 : nil) }
        if helpersHaveBytes && frame != .unavailableHelper {
            networks.append(try network("proxy"))
            helpers.append(bundle("proxy", mb: 271))
        }
        if frame == .unavailableHelper || withUnresolvedNetwork {
            helpers.append(bundle(missingNetwork, mb: 245))
        }
        model.setInventory(
            .init(
                containers: containers, networks: networks, images: [], volumes: [],
                clusters: [cluster], nodes: nodes))
        model.setBuilders(busy ? [try container("buildkit")] : [])
        model.setHost(
            .init(
                root: root, held: hostHeld(frame: frame, containers: containers + nodes),
                helpers: withHelpers ? helpers : [], complete: true, missing: []))
        return model
    }

    private func hostHeld(frame: ResourceDashboardFixture, containers: [DockerContainerSummary])
        -> [String: DashboardHeldVM]
    {
        var held = Dictionary(
            uniqueKeysWithValues: containers.filter { $0.isRunning && !$0.isSession }.map {
                ($0.name, DashboardHeldVM(bytes: 64))
            })
        if frame == .busy || frame == .other { held["buildkit"] = .init(bytes: 64) }
        if frame == .other { held["old-test"] = .init(bytes: 64) }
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
        return shop + analytics + [parent, try container("buildx_buildkit_containerstack")] + sessions
    }

    private func stoppedContainers() throws -> [DockerContainerSummary] {
        let shop = try (1...7).map {
            try container("cp-stub-\($0)", running: false, labels: ["com.docker.compose.project": "cp-stub-e2e"])
        }
        let app = try container("app-db", running: false, labels: ["com.docker.compose.project": "app"])
        let postgres = try container("letai-dev-postgres", running: false, image: "pgvector:0.8.1-pg18-trixie")
        let queue = try container("cpqueue-pg", running: false, image: "postgres:18-alpine")
        return shop + [app, postgres, queue, try container("buildx_buildkit_containerstack", running: false)]
    }

    private func container(
        _ name: String, running: Bool = true, labels: [String: String] = [:], image: String? = nil
    ) throws -> DockerContainerSummary {
        var payload: [String: Any] = [
            "Id": name, "Names": ["/\(name)"], "State": running ? "running" : "exited", "Labels": labels,
        ]
        payload["Image"] = image
        return try JSONDecoder().decode(
            DockerContainerSummary.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func network(_ name: String, owner: String? = nil) throws -> DockerNetworkSummary {
        let payload: [String: Any] = [
            "Id": name, "Name": name, "Labels": owner.map { ["com.docker.compose.project": $0] } ?? [:],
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
) throws {
    guard let directory = ProcessInfo.processInfo.environment["WIRED_DASHBOARD_RENDER_DIR"] else { return }
    let bitmap = try renderOffscreen(view, scheme: scheme, size: CGSize(width: width, height: 680))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let folder = URL(filePath: directory, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let appearance = scheme == .dark ? "dark" : "light"
    try png.write(to: folder.appending(path: "\(name)-\(appearance)-\(width).png"))
}
