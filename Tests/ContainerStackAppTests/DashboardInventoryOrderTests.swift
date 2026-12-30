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
    var started = 0

    init(older: String, newer: String, gates: StepGates) {
        self.older = older
        self.newer = newer
        self.gates = gates
    }

    func send(request: Data) async throws -> Data {
        started += 1
        let first = started == 1
        if first { await gates.pass("old") }
        let body = first ? older : newer
        return Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
}
