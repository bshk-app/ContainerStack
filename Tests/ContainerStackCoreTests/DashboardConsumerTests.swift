import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardConsumerTests {
    @Test
    func pluginSessionAndHelperReferencesUseImmutableEvidence() throws {
        let regular: [DockerContainerSummary] = try decode(
            """
            [{"Id":"parent","ImageID":"sha256:a","Mounts":[],"Labels":{"containerstack.shared.group":"g"}},
             {"Id":"session","Image":"busybox","Mounts":[],"Labels":{
              "containerstack.session.group":"g","containerstack.session.container":"parent"}}]
            """)
        let nodes: [DockerContainerSummary] = try decode(
            """
            [{"Id":"node","ImageID":"sha256:a","State":"exited","Mounts":[{"Type":"volume","Name":"plugin"}]}]
            """)
        let images: [DockerImageSummary] = try decode(
            """
            [{"Id":"sha256:a","RepoTags":["moved:latest"],"Containers":0},
             {"Id":"sha256:b","RepoTags":["docker.io/library/busybox:latest"],"Containers":0},
             {"Id":"sha256:c","RepoTags":["spare:latest"],"Containers":90},
             {"Id":"sha256:c","RepoTags":["alias:latest"]}]
            """)
        let volumes: [DockerVolumeSummary] = try decode(
            """
            [{"Name":"plugin","UsageData":{"Size":4,"RefCount":0}},
             {"Name":"spare","UsageData":{"Size":5,"RefCount":90}}]
            """)
        let inventory = DashboardReferenceInventory(
            containers: regular, clusterNodes: nodes, appleBuilders: [],
            helpers: [.init(networkID: "full", imageReference: "spare:latest", imageDigest: "sha256:hidden")])
        #expect(inventory.unusedImages(images)?.unused == 1)
        #expect(inventory.unusedImages(images)?.total == 3)
        #expect(inventory.unusedVolumes(volumes) == ["spare"])
        let failed = DashboardReferenceInventory(containers: regular, clusterNodes: nil, appleBuilders: [], helpers: [])
        #expect(failed.unusedImages(images) == nil)
        #expect(failed.unusedVolumes(volumes) == nil)
    }

    @Test
    func stackWithStoppedContainersAndLiveHelpersAppearsInBothLists() throws {
        let regular: [DockerContainerSummary] = try decode(
            """
            [{"Id":"app","Names":["/socktainer-dns-ordinary"],"State":"exited",
              "Labels":{"com.docker.compose.project":"web"}}]
            """)
        let networks: [DockerNetworkSummary] = try decode(
            """
            [{"Id":"full-network-id","Name":"web_default","Labels":{"com.docker.compose.project":"web"}},
             {"Id":"external","Name":"external"},
             {"Id":"second-owned","Name":"web_other","Labels":{"com.docker.compose.project":"web"}}]
            """)
        let hosts: [DashboardHelperBundle] = [
            .init(
                name: "socktainer-dns-short", metadata: .init(networkID: "full-network-id"), running: true,
                heldBytes: 12),
            .init(
                name: "socktainer-dns-second", metadata: .init(networkID: "second-owned"), running: true, heldBytes: 3),
            .init(
                name: "socktainer-dns-missing", metadata: .init(networkID: "unknown-full-id"), running: true,
                heldBytes: 8),
            .init(name: "socktainer-dns-external", metadata: .init(networkID: "external"), running: true, heldBytes: 5),
            .init(name: "socktainer-dns-partial", metadata: nil, running: true, heldBytes: 4),
        ]
        let result = DashboardConsumers(
            containers: regular, networks: networks, helpers: hosts,
            diskBytes: ["app": 42])
        let running = result.running(sortedBy: .held)
        #expect(running.first?.name == "web")
        #expect(running.first?.children.last?.kind == .dnsHelper)
        #expect(running.first?.metrics.heldBytes == 15)
        #expect(result.stopped.first?.diskBytes == 42)
        #expect(result.runningVMCount == 5)
        #expect(result.heldBytes == 32)
        #expect(running.contains { $0.kind == .identifying && $0.metrics.heldBytes == 4 })
        #expect(running.contains { $0.networkLabel == "unknown-full-id" })
        for sort in DashboardConsumers.Sort.allCases {
            let stack = result.running(sortedBy: sort).first { $0.name == "web" }
            #expect(stack?.children.map(\.kind) == [.dnsHelper, .dnsHelper])
            #expect(stack?.runningContainerCount == 0)
            #expect(stack?.containerCount == 1)
        }

        let runningContainers: [DockerContainerSummary] = try decode(
            #"[{"Id":"app","Names":["/zz-worker"],"State":"running","Labels":{"com.docker.compose.project":"web"}}]"#)
        let mixed = DashboardConsumers(
            containers: runningContainers, networks: networks, helpers: hosts,
            measured: .init(held: ["zz-worker": .init(bytes: 1)]))
        for sort in DashboardConsumers.Sort.allCases {
            let stack = mixed.running(sortedBy: sort).first { $0.name == "web" }
            #expect(stack?.children.first?.name == "zz-worker")
            #expect(stack?.children.suffix(2).map(\.kind) == [.dnsHelper, .dnsHelper])
        }
    }

    private func decode<T: Decodable>(_ text: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }
}

extension DashboardConsumerTests {
    @Test
    func prioritizesSharedAndPluginIdentityAndSumsOnlyDistinctNodes() throws {
        let clusters = try KubernetesCluster.decodeList(
            Data(
                """
                [{
                  "configuration":{"name":"dev","kubernetesVersion":"1.35","remove":false,"sharedImageStore":false,
                  "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"dev-control","roles":[]},{"name":"dev-worker","roles":[]}]},
                  "status":{"state":"degraded","nodes":[{"name":"dev-control","status":"running"},{"name":"dev-worker","status":"running"}]}
                },{
                  "configuration":{"name":"off","kubernetesVersion":"1.35","remove":false,"sharedImageStore":false,
                  "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"off-node","roles":[]}]},
                  "status":{"state":"stopped","nodes":[{"name":"off-node","status":"stopped"}]}
                }]
                """.utf8))
        let rows: [DockerContainerSummary] = try decode(
            """
            [{"Id":"parent","Names":["/shared"],"State":"running","Labels":{
               "com.docker.compose.project":"web","containerstack.shared.group":"shared"}},
             {"Id":"session","State":"running","Labels":{
               "com.docker.compose.project":"web","containerstack.session.group":"shared","containerstack.session.container":"parent"}},
             {"Id":"ordinary","Names":["/ordinary"],"State":"running","Labels":{"com.docker.compose.project":"web"}},
             {"Id":"control","Names":["/dev-control"],"State":"running","Labels":{"com.docker.compose.project":"web"}}]
            """)
        let nodes: [DockerContainerSummary] = try decode(
            """
            [{"Id":"control","Names":["/dev-control"],"State":"running"},
             {"Id":"control","Names":["/dev-control"],"State":"running"},
             {"Id":"worker","Names":["/dev-worker"],"State":"running"},
             {"Id":"off","Names":["/off-node"],"State":"exited"},
             {"Id":"decoy","Names":["/dev-worker-backup"],"State":"running"}]
            """)
        let apple: [DockerContainerSummary] = try decode(#"[{"Id":"apple","Names":["/buildkit"],"State":"running"}]"#)
        let control = DashboardVM(target: .init(requestName: "dev-control", expectedDockerID: "control"))
        let worker = DashboardVM(target: .init(requestName: "dev-worker", expectedDockerID: "worker"))
        let result = DashboardConsumers(
            containers: rows, networks: [], helpers: [], clusters: clusters, clusterNodes: nodes, appleBuilders: apple,
            measured: .init(
                held: [
                    "dev-control": .init(bytes: 3), "dev-worker": .init(bytes: 2),
                    "dev-worker-backup": .init(bytes: 50),
                ],
                guest: [control: measurement(cpu: 1, bytes: 11), worker: measurement(cpu: 2, bytes: 12)]))
        let running = result.running(sortedBy: .cpu)
        #expect(running.first?.name == "dev")
        #expect(running.first?.metrics.guest.usedBytes == 23)
        #expect(running.first?.metrics.heldBytes == 5)
        #expect(running.first?.children.map(\.name) == ["dev-worker", "dev-control"])
        #expect(running.first { $0.kind == .shared }?.sessionCount == 1)
        #expect(running.first { $0.kind == .compose }?.containerCount == 1)
        #expect(running.first { $0.kind == .appleBuilder }?.name == "Image builder")
        #expect(running.last?.kind == .other)
        #expect(result.running(sortedBy: .held).last?.kind == .other)
        #expect(result.stopped.first?.name == "off")
        #expect(result.stopped.first?.diskBytes == nil)
        #expect(result.targets.count == 5)
        #expect(!result.targets.contains { $0.target.expectedDockerID == "session" })
        #expect(DashboardConsumers(containers: [], networks: [], helpers: []).inventoryComplete)
        #expect(!DashboardConsumers(containers: nil, networks: [], helpers: []).inventoryComplete)
    }

    @Test
    func digestAliasesAndUnresolvedMountsKeepSeparateCoverage() throws {
        let volumes: [DockerVolumeSummary] = try decode(#"[{"Name":"data"}]"#)
        let images: [DockerImageSummary] = try decode(
            """
            [{"Id":"sha256:index","RepoDigests":["docker.io/library/busybox@sha256:manifest"]},
             {"Id":"sha256:moved","RepoTags":["busybox:latest"]}]
            """)
        let regular: [DockerContainerSummary] = try decode(
            """
            [{"Id":"app","ImageID":"sha256:manifest","Image":"busybox","Mounts":[{"Type":"volume"}]}]
            """)
        let inventory = DashboardReferenceInventory(
            containers: regular, clusterNodes: [], appleBuilders: [], helpers: [])
        #expect(inventory.unusedImages(images)?.unused == 1)
        #expect(inventory.unusedVolumes(volumes) == nil)
    }

    private func measurement(cpu: Double, bytes: Int64) -> DashboardConsumerMeasurement {
        .init(rates: DashboardRates(cpuCores: cpu), memory: .init(usage: bytes, fileCache: 0, size: .known(64)))
    }
}

extension DashboardConsumerTests {
    @Test
    func buildxUsesItsOwnConsumerRow() throws {
        let containers: [DockerContainerSummary] = try decode(
            """
            [{"Id":"builder","Names":["/buildx_buildkit_fixture"],"State":"running",
              "Labels":{"com.docker.compose.project":"fixture"}},
             {"Id":"stopped","Names":["/buildx_buildkit_old"],"State":"exited"}]
            """)
        let result = DashboardConsumers(
            containers: containers, networks: [], helpers: [], diskBytes: ["stopped": 9])
        #expect(result.running(sortedBy: .cpu).map(\.kind) == [.buildx])
        #expect(result.targets.map(\.target.expectedDockerID) == ["builder"])
        #expect(result.stopped.map(\.kind) == [.buildx])
        #expect(result.stopped.first?.diskBytes == 9)
    }
}
