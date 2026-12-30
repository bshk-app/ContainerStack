import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardInventoryOrderTests {
    enum List: String, CaseIterable {
        case containers = "/containers/json"
        case networks = "/networks"
        case images = "/images/json"
        case volumes = "/volumes"

        func refresh(_ model: RuntimeViewModel) async {
            switch self {
            case .containers: await model.refreshContainers()
            case .networks: await model.refreshNetworks()
            case .images: await model.refreshImages()
            case .volumes: await model.refreshVolumes()
            }
        }

        @MainActor func identifier(_ model: RuntimeViewModel) -> String? {
            switch self {
            case .containers: model.containers.first?.id
            case .networks: model.networks.first?.id
            case .images: model.images.first?.id
            case .volumes: model.volumes.first?.name
            }
        }

        @MainActor func error(_ model: RuntimeViewModel) -> String? {
            switch self {
            case .containers: model.containersErrorMessage
            case .networks: model.networksErrorMessage
            case .images: model.imagesErrorMessage
            case .volumes: model.volumesErrorMessage
            }
        }

        func body(_ id: String) -> String {
            switch self {
            case .containers: #"[{"Id":"\#(id)","Names":["/\#(id)"],"State":"running"}]"#
            case .networks: #"[{"Id":"\#(id)","Name":"\#(id)","Driver":"nat"}]"#
            case .images: #"[{"Id":"\#(id)","RepoTags":["alpine:latest"]}]"#
            case .volumes: #"{"Volumes":[{"Name":"\#(id)","Driver":"local"}]}"#
            }
        }
    }

    @Test(arguments: List.allCases)
    func lateOlderSuccessCannotOverwriteNewerSuccess(list: List) async {
        let subject = await scenario(list: list)
        #expect(list.identifier(subject.model) == "new")
        await subject.gates.release("old")
        await subject.older.value
        #expect(list.identifier(subject.model) == "new")
        #expect(list.error(subject.model) == nil)
    }

    @Test(arguments: List.allCases)
    func newerFailureStillAllowsOlderSuccess(list: List) async {
        let subject = await scenario(list: list, newerFails: true)
        #expect(list.error(subject.model) != nil)
        await subject.gates.release("old")
        await subject.older.value
        #expect(list.identifier(subject.model) == "old")
        #expect(list.error(subject.model) == nil)
    }

    @Test(arguments: List.allCases)
    func olderFailureReportsItsErrorWithoutReplacingPublishedInventory(list: List) async {
        let subject = await scenario(list: list, olderFails: true)
        await subject.gates.release("old")
        await subject.older.value
        #expect(list.identifier(subject.model) == "new")
        #expect(list.error(subject.model) != nil)
    }

    @Test(arguments: List.allCases)
    func oldEpochFailureDoesNotPublishAnError(list: List) async {
        let subject = await scenario(list: list, olderFails: true)
        subject.model.clearInventoryForStop()
        await subject.gates.release("old")
        await subject.older.value
        #expect(list.identifier(subject.model) == nil)
        #expect(list.error(subject.model) == nil)
    }

    @Test func tickChecksRoutesFromTheNewerPublishedListAfterDroppingTheOldList() async {
        let gates = StepGates()
        let old = """
            [{"Id":"old","Names":["/old"],"State":"running","Ports":[{"PublicPort":80}],
              "NetworkSettings":{"Networks":{"old":{}}}}]
            """
        let new = """
            [{"Id":"new","Names":["/new"],"State":"running","Ports":[{"PublicPort":80}],
              "NetworkSettings":{"Networks":{"new":{}}}}]
            """
        let networkList = """
            [{"Id":"1","Name":"old","Driver":"nat","IPAM":{"Config":[{"Subnet":"192.168.65.0/24"}]}},
             {"Id":"2","Name":"new","Driver":"nat","IPAM":{"Config":[{"Subnet":"192.168.66.0/24"}]}}]
            """
        let transport = OrderedInventoryTransport(
            older: old, newer: new, gates: gates,
            supplemental: [
                "/networks": networkList, "/images/json": "[]", "/volumes": #"{"Volumes":[]}"#,
            ])
        let model = RuntimeViewModel(
            startsRuntime: false,
            client: DockerAPIClient(transport: transport, retryPolicy: .init(maxAttempts: 1, delay: .zero)))
        model.steps = FakeRuntime().steps()
        model.steps.ping = { true }
        model.steps.readRoutingTable = { "192.168.66/24 link#1" }
        model.applyState(socketResponds: true)
        _ = await model.appRootAdvisory.fresh { nil }
        _ = await model.bridgeOwnerAdvisory.fresh { nil }
        await gates.hold("old")

        let tick = Task { await model.probeRuntime() }
        await gates.waitUntilEntered("old")
        await model.refreshContainers()
        await gates.release("old")
        await tick.value

        #expect(model.containers.map(\.id) == ["new"])
        #expect(
            NetworkRouteHealth.publishingNetworks(containers: model.containers, networks: model.networks)
                == [.init(networkName: "new", subnet: "192.168.66.0/24")])
        #expect(model.runtimeState == .running)
    }

    private func scenario(
        list: List, olderFails: Bool = false, newerFails: Bool = false
    ) async -> (model: RuntimeViewModel, older: Task<Void, Never>, gates: StepGates) {
        let gates = StepGates()
        let transport = OrderedInventoryTransport(
            older: olderFails ? "invalid" : list.body("old"),
            newer: newerFails ? "invalid" : list.body("new"), gates: gates)
        let model = RuntimeViewModel(
            startsRuntime: false,
            client: DockerAPIClient(transport: transport, retryPolicy: .init(maxAttempts: 1, delay: .zero)))
        await gates.hold("old")
        let older = Task { await list.refresh(model) }
        await gates.waitUntilEntered("old")
        await list.refresh(model)
        return (model, older, gates)
    }
}

private actor OrderedInventoryTransport: DockerAPITransport {
    let older: String
    let newer: String
    let gates: StepGates
    let supplemental: [String: String]
    var started = 0

    init(older: String, newer: String, gates: StepGates, supplemental: [String: String] = [:]) {
        self.older = older
        self.newer = newer
        self.gates = gates
        self.supplemental = supplemental
    }

    func send(request: Data) async throws -> Data {
        let path = String(String(decoding: request, as: UTF8.self).split(separator: " ")[1].prefix { $0 != "?" })
        let body: String
        if let fixture = supplemental[path] {
            body = fixture
        } else {
            started += 1
            let first = started == 1
            if first { await gates.pass("old") }
            body = first ? older : newer
        }
        return Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
}
