import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardDiskAccountingTests {
    @Test
    func partitionsAllocationsAndUsesPublishedStoppedState() throws {
        let disk = try decode(
            """
            {"LayersSize":100,"Containers":[
              {"Id":"main","Names":["/main"],"State":"running","SizeRw":12,"SizeRootFs":500},
              {"Id":"main","Names":["/main"],"SizeRw":12},
              {"Id":"missing","Names":["/a"],"SizeRw":12},
              {"Id":"builder","Names":["/buildx_buildkit_local0"],"SizeRw":4}],
              "Volumes":[{"Name":"buildx_buildkit_old0_state","UsageData":{"Size":3}},
              {"Name":"v","UsageData":{"Size":9}},{"Name":"v","UsageData":{"Size":9}}],"BuildCache":[{"Size":1000}]}
            """)
        let stopped = try containers(
            #"[{"Id":"main","State":"exited"},{"Id":"builder","Names":["/buildx_buildkit_local0"],"State":"exited"}]"#)
        let result = DashboardDiskAccounting(snapshot: disk, containers: stopped)
        #expect(result.images.bytes == 100)
        #expect(result.containers.bytes == 24)
        #expect(result.volumes.bytes == 9)
        #expect(result.builders.bytes == 7)
        #expect(result.containerBytes["builder"] == 4)
        #expect(result.total == 140)
        #expect(result.stoppedContainers.bytes == 12)
        #expect(result.buildersStopped == true)
        #expect(
            result.largest.map(\.name) == ["a", "main", "v", "buildx_buildkit_local0", "buildx_buildkit_old0_state"])
        let running = try containers(
            #"[{"Id":"main","State":"running"},{"Id":"builder","Names":["/buildx_buildkit_local0"],"State":"running"}]"#
        )
        let beforeStop = DashboardDiskAccounting(snapshot: disk, containers: running)
        #expect(beforeStop.stoppedContainers.bytes == 0)
        #expect(beforeStop.buildersStopped == false)
        #expect(DashboardDiskAccounting(snapshot: disk, containers: []).stoppedContainers.bytes == 0)
    }

    @Test
    func missingNegativeZeroAndOverflowKeepCoverage() throws {
        let disk = try decode(
            """
            {"LayersSize":-1,"Containers":[{"Id":"a","SizeRw":0},{"Id":"b","SizeRw":-1},{"Id":"c"}]}
            """)
        let result = DashboardDiskAccounting(snapshot: disk, containers: nil)
        #expect(result.images.bytes == nil)
        #expect(result.containers.bytes == 0)
        #expect(!result.containers.complete)
        #expect(result.volumes.bytes == nil)
        #expect(result.total == nil)
        let overflow = try decode(
            """
            {"LayersSize":9223372036854775807,"Containers":[],"Volumes":[{"Name":"v","UsageData":{"Size":1}}]}
            """)
        #expect(DashboardDiskAccounting(snapshot: overflow, containers: []).total == nil)
    }

    @Test
    func capacityTracksSessionRootAndClampsGeometry() throws {
        var capacity = DashboardDiskCapacity()
        let old = URL(fileURLWithPath: "/old")
        let new = URL(fileURLWithPath: "/new")
        let usage = DashboardDiskCapacity.Space(total: 100, available: 30)
        #expect(capacity.space(liveRoot: nil) { _ in usage } == nil)
        capacity.recordSnapshot(root: old)
        #expect(capacity.space(liveRoot: nil) { $0 == old ? usage : nil } == usage)
        #expect(capacity.space(liveRoot: nil) { _ in nil } == nil)
        #expect(capacity.space(liveRoot: new) { $0 == new ? usage : nil } == usage)
        #expect(capacity.space(liveRoot: nil) { $0 == new ? usage : nil } == usage)
        #expect(usage.bar(reported: 90).reported == 70)
        #expect(usage.bar(reported: 90).other == 0)
        #expect(usage.bar(reported: nil).reported == nil)
        #expect(usage.bar(reported: nil).other == 70)
    }

    private func decode(_ text: String) throws -> DashboardDiskUsage {
        try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(text.utf8))
    }

    private func containers(_ text: String) throws -> [DockerContainerSummary] {
        try JSONDecoder().decode([DockerContainerSummary].self, from: Data(text.utf8))
    }
}

extension DashboardDiskAccountingTests {
    @Test
    func installedBridgeDiskFixtureReconcilesReportedScope() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/dashboard-disk-usage.json")
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(contentsOf: path))
        let accounting = DashboardDiskAccounting(snapshot: disk, containers: disk.containers)
        #expect(accounting.images.bytes == 14_340_816_896)
        #expect(accounting.containers.bytes == 545_914_880)
        #expect(accounting.stoppedContainers.bytes == 545_914_880)
        #expect(accounting.builders.bytes == 3_537_960_960)
        #expect(accounting.buildersStopped == true)
        #expect(disk.images?.count == 3)
    }
}

extension DashboardDiskAccountingTests {
    @Test
    func capacitySelectsLargerAvailableResourceValue() {
        let inputs: [(important: Int64?, plain: Int?, expected: Int64?)] = [
            (0, 40, 40), (0, 0, 0), (30, 40, 40), (60, 40, 60),
            (nil, 40, 40), (-1, 40, 40), (-1, nil, nil), (nil, nil, nil),
        ]
        for input in inputs {
            let space = DashboardDiskCapacity.space(
                isDirectory: true, total: 100, important: input.important, plain: input.plain)
            #expect(space?.available == input.expected)
        }
    }

    @Test
    func capacityReadReturnsSpaceForTemporaryDirectory() throws {
        let space = try #require(DashboardDiskCapacity.read(FileManager.default.temporaryDirectory))
        #expect(space.total > 0)
        #expect(space.available <= space.total)
    }

    @Test
    func capacityResourceReadRefreshesValuesOnAKeptURL() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appending(path: "growing-file")
        try Data(repeating: 0, count: 1000).write(to: file)
        let first = try DashboardDiskCapacity.readResourceValues(file, forKeys: [.fileSizeKey])
        #expect(first.fileSize == 1000)

        try Data(repeating: 0, count: 1500).write(to: file)
        let second = try DashboardDiskCapacity.readResourceValues(file, forKeys: [.fileSizeKey])
        #expect(second.fileSize == 1500)
    }

    @Test
    func capacityReadRejectsAFileReplacingTheMeasuredDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let root = directory.appending(path: "runtime", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        _ = try #require(DashboardDiskCapacity.read(root))
        try FileManager.default.removeItem(at: root)
        try Data().write(to: root)
        #expect(DashboardDiskCapacity.read(root) == nil)
    }

    @Test
    func capacityReadRejectsMissingPath() {
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(DashboardDiskCapacity.read(missing) == nil)
    }

    @Test
    func largestContainsExactlySixInSizeAndNameOrder() throws {
        let disk = try decode(
            """
            {"Volumes":[{"Name":"g","UsageData":{"Size":1}},{"Name":"b","UsageData":{"Size":4}},
            {"Name":"a","UsageData":{"Size":4}},{"Name":"c","UsageData":{"Size":3}},
            {"Name":"d","UsageData":{"Size":3}},{"Name":"f","UsageData":{"Size":2}},
            {"Name":"e","UsageData":{"Size":2}}]}
            """)
        let result = DashboardDiskAccounting(snapshot: disk, containers: [])
        #expect(result.largest.map(\.name) == ["a", "b", "c", "d", "e", "f"])
    }

    @Test
    func referenceCoverageExcludesHelpersAndPluginsAndTotalsUnusedVolumes() throws {
        let disk = try decode(
            """
            {"Containers":[{"Id":"app","SizeRw":8,"Mounts":[{"Type":"volume","Name":"used"}]},
              {"Id":"node","SizeRw":90,"Mounts":[]},{"Id":"apple","SizeRw":80,"Mounts":[]},
              {"Id":"dns","Names":["/socktainer-dns-short"],"SizeRw":70}],
            "Volumes":[{"Name":"used","UsageData":{"Size":60}},{"Name":"unused","UsageData":{"Size":20}},
              {"Name":"buildx_buildkit_fixture_state","UsageData":{"Size":30}}]}
            """)
        let app = try containers(#"[{"Id":"app","Mounts":[{"Type":"volume","Name":"used"}]}]"#)
        let nodes = try containers(#"[{"Id":"node","Mounts":[]}]"#)
        let builders = try containers(#"[{"Id":"apple","Mounts":[]}]"#)
        let helpers = [
            DashboardHelperBundle(
                name: "socktainer-dns-short", metadata: .init(networkID: "full"),
                running: false, heldBytes: nil)
        ]
        let references = DashboardReferenceInventory(
            containers: app, clusterNodes: nodes, appleBuilders: builders, bundles: helpers)
        let result = DashboardDiskAccounting(
            snapshot: disk, containers: app, references: references, publishedVolumes: disk.volumes)
        #expect(result.containers.bytes == 8)
        #expect(result.exclusions == [.dnsHelper, .cluster, .appleBuilder])
        #expect(result.exclusionCoverageKnown)
        #expect(result.unusedVolumes.bytes == 20)
        #expect(result.unusedVolumes.complete)

        let partial = DashboardReferenceInventory(
            containers: app, clusterNodes: nodes, appleBuilders: nil, bundles: helpers)
        let incomplete = DashboardDiskAccounting(
            snapshot: disk, containers: app, references: partial, publishedVolumes: disk.volumes)
        #expect(incomplete.exclusions == [.dnsHelper, .cluster])
        #expect(!incomplete.exclusionCoverageKnown)
        #expect(incomplete.unusedVolumes.bytes == nil)
    }
}
