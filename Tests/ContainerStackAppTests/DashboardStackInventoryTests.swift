import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardStackInventoryTests {
    @Test func openStacksReloadsWhenPublishedContainerStatesChange() async throws {
        let created = [(name: "front", state: "created"), (name: "back", state: "created")]
        let running = [(name: "front", state: "running"), (name: "back", state: "running")]
        let stopped = [(name: "front", state: "running"), (name: "back", state: "exited")]
        let model = await subject([created, running, stopped, stopped, Array(stopped.reversed())])
        try await publish(model, running: 0, total: 2, shouldReload: true)
        try await publish(model, running: 2, total: 2, shouldReload: true)
        try await publish(model, running: 1, total: 2, shouldReload: true)
        try await publish(model, running: 1, total: 2, shouldReload: false)
        try await publish(model, running: 1, total: 2, shouldReload: false)
    }

    @Test func openStacksReloadsWhenProjectContainersAreAddedOrRemoved() async throws {
        let front = (name: "front", state: "running")
        let back = (name: "back", state: "running")
        let model = await subject([[front], [front, back], [back]])
        try await publish(model, running: 1, total: 1, shouldReload: true)
        try await publish(model, running: 2, total: 2, shouldReload: true)
        try await publish(model, running: 1, total: 1, shouldReload: true)
    }

    @Test func stackReloadPublishesBeforeOneCoalescedFollowUp() async throws {
        let front = (name: "front", state: "running")
        let model = await subject([[front], [("front", "exited")], [front]])
        await model.refreshContainers()
        let stack = try #require(model.allStacks.first)
        let gates = StepGates()
        let sequence = StackReaderSequence()
        await gates.hold("first")
        await gates.hold("follow-up")
        let read: @Sendable (ComposeStack) async throws -> [ComposeServiceStatus] = { _ in
            let count = await sequence.next()
            if count == 1 { await gates.pass("first") }
            if count == 2 { await gates.pass("follow-up") }
            return [.init(name: "request-\(count)", state: "running", health: nil, publishedPorts: [], isRunning: true)]
        }
        let reload = model.scheduleStackReload(readConfig: { _ in nil }, readStatus: read)
        await gates.waitUntilEntered("first")
        await model.refreshContainers()
        let second = model.scheduleStackReload(readConfig: { _ in nil }, readStatus: read)
        await model.refreshContainers()
        let third = model.scheduleStackReload(readConfig: { _ in nil }, readStatus: read)
        await gates.release("first")
        await gates.waitUntilEntered("follow-up")
        #expect(model.stackStatuses[stack.id]?.map(\.name) == ["request-1"])
        #expect(await sequence.count == 2)
        await gates.release("follow-up")
        await reload.value
        await second.value
        await third.value
        #expect(await sequence.count == 2)
        #expect(model.stackStatuses[stack.id]?.map(\.name) == ["request-2"])
    }

    @Test func launchReloadFollowsRegistryLoadAtTheSameRevision() async throws {
        let model = await subject([[("front", "running")]])
        await model.refreshContainers()
        let discovered = try #require(model.allStacks.first)
        let registered = ComposeStack(name: discovered.name, fileURL: discovered.fileURL)
        let revision = model.stackRefreshRevision
        let reads = StackReaderSequence()
        let gates = StepGates()
        await gates.hold("discovered")
        let config: @Sendable (ComposeStack) async throws -> ComposeProjectModel? = { _ in nil }
        let status: @Sendable (ComposeStack) async throws -> [ComposeServiceStatus] = { stack in
            _ = await reads.next()
            if stack.id == discovered.id { await gates.pass("discovered") }
            return [.init(name: "worker", state: "running", health: nil, publishedPorts: [], isRunning: true)]
        }
        model.stackReloadReaders = .init(config: config, status: status)
        let launch = Task { await model.refreshStacks() }
        await gates.waitUntilEntered("discovered")
        #expect(model.stackReloadTask != nil)
        model.stacks = [registered]
        #expect(model.stackRefreshRevision == revision)
        #expect(model.allStacks.map(\.id) == [registered.id])

        let followUps = (1...3).map { _ in model.scheduleStackReload(readConfig: config, readStatus: status) }
        await gates.release("discovered")
        await launch.value
        for followUp in followUps { await followUp.value }
        #expect(await reads.count == 2)
        #expect(model.stackStatuses[registered.id]?.map(\.name) == ["worker"])
    }

    @Test func timedOutStackReadPublishesPeersAndAllowsAnotherReload() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let docker = directory.appending(path: "docker")
        let marker = directory.appending(path: "started")
        let script = #"""
            #!/bin/sh
            case "$*" in
              *" config "*) printf '%s\n' '{"services":{}}' ;;
              *"--project-name slow "*)
                if [ ! -f '\#(marker.path)' ]; then
                    : > '\#(marker.path)'
                    exec /bin/sleep 2
                fi
                printf '%s\n' '[{"Service":"slow","State":"running"}]' ;;
              *) printf '%s\n' '[{"Service":"ready","State":"running"}]' ;;
            esac
            """#
        try script.write(to: docker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: docker.path)
        let runner = ComposeRunner(
            socketPath: "/fixture/socket", executablePath: docker.path, readTimeout: .milliseconds(750))
        let model = await subject([])
        let slow = ComposeStack(name: "slow", fileURL: directory.appending(path: "slow.yaml"))
        let ready = ComposeStack(name: "ready", fileURL: directory.appending(path: "ready.yaml"))
        model.stacks = [slow, ready]
        model.stackReloadReaders = .init(
            config: { try await runner.config(stack: $0) }, status: { try await runner.status(stack: $0) })

        await model.refreshStacks()
        #expect(model.stackStatuses[slow.id] == nil)
        #expect(model.stackStatuses[ready.id]?.first?.isRunning == true)
        #expect(model.stackMessage?.contains("slow status") == true)
        #expect(model.stackMessage?.contains("0.75s") == true)
        await model.refreshStacks()
        #expect(model.stackStatuses[slow.id]?.first?.isRunning == true)
        #expect(model.stackMessage == nil)
    }

    private func subject(_ replies: [[(name: String, state: String)]]) async -> RuntimeViewModel {
        let transport = DashboardIntegrationTransport()
        await transport.setContainerReplies(
            replies.map { list in
                let rows = list.map { name, state in
                    #"""
                    {"Id":"\#(name)","Names":["/\#(name)"],"State":"\#(state)","Labels":{
                      "com.docker.compose.project":"demo",
                      "com.docker.compose.project.config_files":"/fixture/compose.yaml"}}
                    """#
                }
                return "[" + rows.joined(separator: ",") + "]"
            })
        let model = RuntimeViewModel(
            startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport, retryPolicy: .init(maxAttempts: 1, delay: .zero)))
        model.applyState(socketResponds: true)
        return model
    }

    private func publish(_ model: RuntimeViewModel, running: Int, total: Int, shouldReload: Bool) async throws {
        let revision = model.stackRefreshRevision
        let stacksView = Task {
            await awaitDashboardValue { model.stackRefreshRevision != revision }
            guard !Task.isCancelled else { return }
            await model.refreshStacks(
                readConfig: { _ in nil },
                readStatus: { stack in
                    await MainActor.run {
                        model.containers.filter { $0.composeProject == stack.name }.map {
                            ComposeServiceStatus(
                                name: $0.name, state: $0.state ?? "", health: nil, publishedPorts: [],
                                isRunning: $0.isRunning)
                        }
                    }
                })
        }
        await model.refreshContainers()
        let changed = model.stackRefreshRevision != revision
        #expect(changed == shouldReload)
        if !changed { stacksView.cancel() }
        await stacksView.value
        let stack = try #require(model.allStacks.first)
        let statuses = try #require(model.stackStatuses[stack.id])
        #expect(statuses.count == total)
        #expect(statuses.count(where: \.isRunning) == running)
    }
}

private actor StackReaderSequence {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}
