import ContainerStackCore
import Foundation
import Synchronization
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardScanOwnershipTests {
    @Test func unknownNetworkListPreservesTheHelperFootprint() throws {
        let helper = DashboardHelperBundle(
            name: "socktainer-dns-short", metadata: .init(networkID: "full-network-id"),
            running: true, heldBytes: 45)
        let subject = Fixture(helpers: [helper])
        let network = try JSONDecoder().decode(
            DockerNetworkSummary.self, from: Data(#"{"Id":"full-network-id","Name":"frontend"}"#.utf8))
        subject.model.setInventory(.init(containers: [], networks: [network], clusters: [], nodes: []))
        subject.model.setBuilders([])
        subject.model.setHost(
            .init(root: URL(filePath: "/fixture/runtime"), held: [:], helpers: [helper], complete: true, missing: []))
        #expect(subject.state.running.first?.target == .network(network.id))
        subject.model.setInventory(.init(containers: [], clusters: [], nodes: []))
        let row = try #require(subject.state.running.first)
        #expect(row.stop == .unavailable(networkID: network.id))
        #expect(row.held?.bytes == 45)
        #expect(subject.state.budgets?.memory.held?.bytes == 45)
    }

    @Test func departedVMIsRemovedFromTheAcceptedScansMissingNames() throws {
        let subject = Fixture()
        subject.model.setInventory(.init(containers: [try container("docker-id-1")]))
        subject.model.setHost(
            .init(
                root: URL(filePath: "/fixture/runtime"),
                held: ["worker": .init(bytes: nil), "survivor": .init(bytes: 64)],
                helpers: [], complete: true, missing: ["worker"]))
        #expect(subject.state.budgets?.memory.missing == ["worker"])
        subject.model.setInventory(.init(containers: []))
        #expect(subject.model.displayHost?.missing.isEmpty == true)
        #expect(subject.state.budgets?.memory.missing.isEmpty == true)
        #expect(subject.state.budgets?.memory.held?.bytes == 64)
        #expect(subject.state.budgets?.memory.held?.partial == false)
    }

    @Test func successfulNetworkDepartureIsRecordedWhileANewerFailureStays() throws {
        let helper = DashboardHelperBundle(
            name: "socktainer-dns-short", metadata: .init(networkID: "full-network-id"),
            running: true, heldBytes: 45)
        let subject = Fixture(helpers: [helper])
        let network = try JSONDecoder().decode(
            DockerNetworkSummary.self, from: Data(#"{"Id":"full-network-id","Name":"frontend"}"#.utf8))
        subject.model.setInventory(.init(containers: [], networks: [network], clusters: [], nodes: []))
        subject.model.setBuilders([])
        subject.model.setHost(subject.host(identity: "fixture"))
        #expect(subject.state.running.contains { $0.target == .network(network.id) })

        subject.model.setInventory(
            .init(containers: [], networks: [], clusters: [], nodes: [], failedLists: [.networks]))
        #expect(!subject.state.running.contains { $0.stop != nil })
        subject.model.setInventory(.init(containers: [], networks: [], clusters: [], nodes: []))
        #expect(!subject.state.running.contains { $0.stop != nil })
        #expect(subject.model.displayHost?.helpers?.isEmpty == true)
    }

    enum Source: CaseIterable {
        case containers, builders, nodes
    }

    @Test(arguments: [false, true])
    func returningNameWaitsForANewScanAndKeepsItsFirstSample(recreated: Bool) async throws {
        let subject = Fixture()
        let old = try container("docker-id-1")
        let current = try container(recreated ? "docker-id-2" : old.id)
        await subject.transport.setReplyID(current.id, for: "worker")
        subject.show()
        defer { subject.hide() }
        await awaitDashboardValue { subject.model.hasCurrentHost && subject.model.hasCurrentBuilders }
        subject.model.setInventory(.init(containers: [old]))
        subject.model.setHost(subject.host(identity: "old-pid"))
        #expect(subject.model.targets.first?.startIdentity == "old-pid")
        if !recreated { subject.model.setInventory(.init(containers: [])) }
        subject.model.setInventory(.init(containers: [current]))
        #expect(subject.state.running.first?.held == nil)
        #expect(subject.model.targets.first?.startIdentity == nil)
        await awaitDashboardValue { subject.model.round?.measurements.values.first?.stats != nil }
        let first = try #require(subject.state.running.first)
        #expect(first.used != nil)
        let start = subject.clock.now
        await subject.clock.waitForSleeper(at: start + .seconds(5), count: 2)
        await subject.scans.hold("scan")
        await subject.clock.advance(1)
        await subject.scans.hold("scan")
        subject.model.setHost(subject.host(identity: "new-pid"))
        #expect(subject.model.targets.first?.startIdentity == "new-pid")
        #expect(subject.state.running.first?.held?.bytes == 277)
        #expect(subject.state.running.first?.used?.bytes == first.used?.bytes)
        await subject.clock.advance(4)
        await subject.transport.gates.waitUntilEntered("stats", count: 2)
        await awaitDashboardValue { subject.model.round?.history.last?.time == subject.clock.now }
        #expect(subject.state.running.first?.cpuText == "0.39")
    }

    @Test func scanStartedBeforeDepartureCannotRestoreTheOldFootprint() async throws {
        let subject = Fixture()
        subject.model.setInventory(
            .init(containers: [try container("docker-id-1")], networks: [], clusters: [], nodes: []))
        await subject.scans.hold("scan")
        subject.show()
        defer { subject.hide() }
        await subject.scans.waitUntilEntered("scan")
        subject.model.setInventory(.init(containers: [], networks: [], clusters: [], nodes: []))
        await subject.scans.release("scan")
        await awaitDashboardValue { subject.model.hasCurrentHost && subject.model.hasCurrentBuilders }
        #expect(subject.state.running.isEmpty)
        #expect(subject.state.strip?.title == "No VMs are running")
        await subject.clock.waitForSleeper(at: subject.clock.now + .seconds(5))
        await subject.clock.advance(5)
        await subject.scans.waitUntilEntered("scan", count: 2)
        await awaitDashboardValue { subject.state.running.first?.name == "Other VMs" }
        #expect(subject.state.running.first?.held?.bytes == 277)
    }

    @Test(arguments: Source.allCases)
    func unavailableListKeepsItsFootprintAsOtherVM(source: Source) throws {
        let subject = Fixture()
        let container = try container("docker-id-1")
        try publish([container], source: source, to: subject.model)
        subject.model.setHost(subject.host(identity: "worker-pid"))
        try publish(nil, source: source, to: subject.model)
        let unknown = subject.state
        #expect(unknown.running.map(\.name) == ["Other VMs"])
        #expect(unknown.budgets?.memory.held?.bytes == 277)
        #expect(unknown.strip?.title != "No VMs are running")

        try publish([container], source: source, to: subject.model)
        let rows = subject.state.running.flatMap { $0.children.isEmpty ? [$0] : $0.children }
        #expect(rows.first?.name == (source == .builders ? "Image builder" : "worker"))
        #expect(rows.first?.held?.bytes == 277)
    }

    @Test(arguments: [Source.builders, .nodes])
    func knownPluginListDepartureHidesTheOldFootprint(source: Source) throws {
        let subject = Fixture()
        try publish([try container("docker-id-1")], source: source, to: subject.model)
        subject.model.setHost(subject.host(identity: "worker-pid"))
        try publish([], source: source, to: subject.model)
        #expect(subject.state.running.isEmpty)
        #expect(subject.state.strip?.title == "No VMs are running")
        subject.model.setHost(subject.host(identity: "worker-pid"))
        #expect(subject.state.running.map(\.name) == ["Other VMs"])
        #expect(subject.state.running.first?.held?.bytes == 277)
    }

    @Test(arguments: [false, true])
    func composeDownHidesTheHelperWithItsRemovedNetwork(hidden: Bool) async throws {
        let helper = DashboardHelperBundle(
            name: "socktainer-dns-short", metadata: .init(networkID: "full-network-id"),
            running: true, heldBytes: 45)
        let subject = Fixture(helpers: [helper])
        let network = try JSONDecoder().decode(
            DockerNetworkSummary.self,
            from: Data(
                #"{"Id":"full-network-id","Name":"frontend","Labels":{"com.docker.compose.project":"demo"}}"#.utf8))
        subject.model.setInventory(
            .init(containers: [try container("docker-id-1")], networks: [network], clusters: [], nodes: []))
        subject.show()
        defer { subject.hide() }
        await awaitDashboardValue { subject.model.hasCurrentHost && subject.model.hasCurrentBuilders }
        #expect(subject.state.running.first?.children.contains { $0.stop == .compose } == true)
        if hidden { subject.hide() }
        subject.model.setInventory(.init(containers: [], networks: [], clusters: [], nodes: []))
        if hidden { subject.show() }
        #expect(subject.state.running.isEmpty)
        #expect(subject.state.strip?.title == "No VMs are running")
    }

    private func publish(
        _ rows: [DockerContainerSummary]?, source: Source, to subject: DashboardMetricsModel
    ) throws {
        let cluster = try #require(KubernetesCluster.decodeList(Data(Self.cluster.utf8)).first)
        subject.setBuilders(source == .builders ? rows : [])
        subject.setInventory(
            .init(
                containers: source == .containers ? rows : [], networks: [],
                clusters: source == .nodes ? rows.map { $0.isEmpty ? [] : [cluster] } : [],
                nodes: source == .nodes ? rows : []))
    }

    private func container(_ id: String) throws -> DockerContainerSummary {
        try JSONDecoder().decode(
            DockerContainerSummary.self,
            from: Data(
                #"{"Id":"\#(id)","Names":["/worker"],"State":"running","Labels":{"com.docker.compose.project":"demo"}}"#
                    .utf8))
    }

    private static let cluster = """
        [{"configuration":{"name":"demo","kubernetesVersion":"1.33","remove":false,"sharedImageStore":false,
          "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"worker","roles":["worker"]}]},
          "status":{"state":"running","nodes":[{"name":"worker","status":"running"}]}}]
        """
}

@MainActor
private struct Fixture {
    let clock = DashboardIntegrationClock()
    let transport = DashboardIntegrationTransport()
    let status = DashboardIntegrationStatus()
    let scans = StepGates()
    let model: DashboardMetricsModel
    let helpers: [DashboardHelperBundle]

    init(helpers: [DashboardHelperBundle] = []) {
        self.helpers = helpers
        let clock = clock
        let scans = scans
        model = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    await scans.pass("scan")
                    return .init(
                        root: root, held: ["worker": .init(bytes: 277, startIdentity: "new-pid")],
                        helpers: helpers, complete: true, missing: [])
                }, capacity: { _ in nil }))
        model.setRuntime(.init(state: .running, executable: "/fixture/container"))
    }

    var state: ResourceDashboardState { model.presentation(runtime: .running) }

    func host(identity: String) -> DashboardHostMetrics {
        .init(
            root: URL(filePath: "/fixture/runtime"), held: ["worker": .init(bytes: 277, startIdentity: identity)],
            helpers: helpers, complete: true, missing: [])
    }

    func show() {
        let status = status
        let clock = clock
        model.setVisible(true, probe: { await status.probe(at: clock.now) }, latestStatus: { await status.latest })
    }

    func hide() {
        model.setVisible(false, probe: {}, latestStatus: { nil })
        Task { await scans.release("scan") }
    }
}
