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
