import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardMemoryTests {
    @Test
    func cacheValidityAndNearLimit() {
        let size = DashboardMemory.Size.known(1000)
        let exact = DashboardMemory.Member(usage: 1000, fileCache: 100, size: size)
        #expect(exact.measurement.usedBytes == 900)
        #expect(exact.measurement.fileCacheBytes == 100)
        #expect(exact.measurement.labels.header == "Used inside the VMs, excluding file cache")
        #expect(exact.measurement.labels.accessibleColumn == "Memory used, excluding file cache / VM size")
        #expect(exact.isNearLimit)
        #expect(!DashboardMemory.Member(usage: 999, fileCache: 100, size: size).isNearLimit)
        #expect(DashboardMemory.Member(usage: 900, fileCache: 0, size: size).isNearLimit)

        for file in [nil, -1, 1001] as [Int64?] {
            let member = DashboardMemory.Member(usage: 1000, fileCache: file, size: size)
            #expect(member.measurement.usedBytes == 1000)
            #expect(member.measurement.fileCacheBytes == nil)
            #expect(member.measurement.labels.header == "Used inside the VMs, with file cache")
            #expect(member.measurement.labels.accessibleColumn == "Memory used, with file cache / VM size")
            #expect(!member.isNearLimit)
        }

        let malformed = Data(
            #"{"id":"a","read":"2026-12-28T00:00:00Z","memory_stats":{"usage":900,"stats":{"file":"invalid","inactive_file":300}}}"#
                .utf8)
        let stats = try? JSONDecoder().decode(DashboardStats.self, from: malformed)
        #expect(stats?.memoryUsage == 900)
        #expect(stats?.fileCache == nil)
    }

    @Test
    func groupCombinesRawUsageAndRequiresMatchingCoverageForBar() {
        let left = DashboardMemory.Member(usage: 900, fileCache: 50, size: .known(1000))
        let right = DashboardMemory.Member(usage: 600, fileCache: nil, size: .known(1000))
        let group = DashboardMemory.measure([left, right])
        #expect(group.usedBytes == 1500)
        #expect(group.fileCacheBytes == nil)
        #expect(group.bar?.usedFraction == 0.75)
        #expect(group.usageComplete)

        let unmeasured = DashboardMemory.Member(usage: nil, fileCache: nil, size: .known(1000))
        let unlimited = DashboardMemory.Member(usage: 100, fileCache: 0, size: .withoutLimit)
        #expect(DashboardMemory.measure([left, unmeasured]).bar == nil)
        #expect(!DashboardMemory.measure([left, unmeasured]).usageComplete)
        #expect(DashboardMemory.measure([left, unlimited]).bar == nil)
        #expect(unlimited.measurement.usedBytes == 100)
        #expect(unlimited.measurement.bar == nil)
        let commitment = DashboardMemory.commitment(sizes: [.known(1000)], hostBytes: 1500)
        let bars = DashboardMemory.hostBars(heldBytes: 2000, guest: group, commitment: commitment)
        #expect(bars.held == 1)
        #expect(bars.guest?.usedFraction == 1)
        #expect(bars.configured == 2.0 / 3)
        let noHost = DashboardMemory.commitment(sizes: [.known(1000)], hostBytes: nil)
        #expect(DashboardMemory.hostBars(heldBytes: 2000, guest: group, commitment: noHost).held == nil)
    }

    @Test
    func completenessAndBandsUseKnownSubtotal() {
        for (size, completeBand, incompleteBand) in [
            (499, DashboardMemory.Band.within, DashboardMemory.Band.notMeasured),
            (500, .approaching, .notMeasured), (799, .approaching, .notMeasured), (800, .high, .high),
        ] {
            let known = DashboardMemory.Size.known(Int64(size))
            let complete = DashboardMemory.commitment(sizes: [known, .withoutLimit], hostBytes: 1000)
            let incomplete = DashboardMemory.commitment(sizes: [known, .unknown, .withoutLimit], hostBytes: 1000)
            #expect(complete.band == completeBand)
            #expect(complete.unknownCount == 0)
            #expect(incomplete.band == incompleteBand)
            #expect(incomplete.unknownCount == 1)
            #expect(incomplete.measured.configuredBytes == Int64(size))
            #expect(incomplete.measured.containersWithoutLimit == 1)
        }
        #expect(DashboardMemory.commitment(sizes: [.known(1000)], hostBytes: nil).band == .notMeasured)
    }

    @Test
    func binaryFormatter() {
        #expect(ByteSize.formattedMemory(nil) == "—")
        #expect(ByteSize.formattedMemory(-1) == "—")
        #expect(ByteSize.formattedMemory(0) == "0 B")
        #expect(ByteSize.formattedMemory(1023) == "1023 B")
        #expect(ByteSize.formattedMemory(1024) == "1 KB")
        #expect(ByteSize.formattedMemory(1 << 20) == "1 MB")
        #expect(ByteSize.formattedMemory(512 << 20) == "512 MB")
        #expect(ByteSize.formattedMemory(633_025_331) == "604 MB")
        #expect(ByteSize.formattedMemory(1 << 30) == "1 GB")
        #expect(ByteSize.formattedMemory(3 << 29) == "1.5 GB")
        #expect(ByteSize.formattedMemory(11 << 29) == "5.5 GB")
        #expect(ByteSize.formattedMemory(1_073_427_251) == "1 GB")
        #expect(ByteSize.formattedMemory(34_359_738_368) == "32 GB")
        #expect(ByteSize.formattedMemory(1 << 40) == "1 TB")
        #expect(ByteSize.formattedMemory(1 << 50) == "1 PB")
        #expect(ByteSize.formattedMemory(1 << 60) == "1 EB")
    }

    @Test
    func inspectCachesSuccessFailureAndInvalidatesOnlyAffectedIncarnations() async {
        let inspections = DashboardTestRequests()
        let left = DashboardVM(target: .init(requestName: "left", expectedDockerID: "left"))
        let right = DashboardVM(target: .init(requestName: "right", expectedDockerID: "right"))
        let cache = DashboardInspectCache { target in
            await inspections.record(target)
            if target == right.target { throw DockerAPIError.httpStatus(404, message: nil) }
            return 4096
        }
        await cache.configure(runtime: "first", visible: true, targets: [left, right])
        #expect(await cache.size(for: left) == .known(4096))
        #expect(await cache.size(for: right) == .unknown)
        #expect(await cache.size(for: left) == .known(4096))
        #expect(await cache.size(for: right) == .unknown)
        #expect(await inspections.counts == [left.target: 1, right.target: 1])
        await cache.invalidate([right])
        #expect(await cache.size(for: left) == .known(4096))
        #expect(await cache.size(for: right) == .unknown)
        #expect(await inspections.counts == [left.target: 1, right.target: 2])
        let restart = DashboardVM(target: left.target, startIdentity: "restart")
        await cache.configure(runtime: "first", visible: false, targets: [restart, right])
        #expect(await cache.size(for: restart) == nil)
        await cache.configure(runtime: "first", visible: true, targets: [restart, right])
        #expect(await cache.size(for: restart) == .known(4096))
        #expect(await cache.size(for: right) == .unknown)
        #expect(await inspections.counts == [left.target: 2, right.target: 2])
        await cache.configure(runtime: "second", visible: true, targets: [restart, right])
        #expect(await cache.size(for: restart) == .known(4096))
        #expect(await cache.size(for: right) == .unknown)
        #expect(await inspections.counts == [left.target: 3, right.target: 3])
    }

    @Test
    func transportFailureIsRetryableAndWrongIdentityIsDiscarded() async {
        let vm = DashboardSamplerTests.vm("inspect")
        let requests = DashboardTestRequests()
        let cache = DashboardInspectCache { target in
            await requests.record(target)
            switch await requests.counts[target] {
            case 1: throw UnixSocketError.timedOut
            case 2: throw DashboardInspectError.identityMismatch
            default: return 2048
            }
        }
        await cache.configure(runtime: "runtime", visible: true, targets: [vm])
        #expect(await cache.state(for: vm) == .unattempted)
        #expect(await cache.size(for: vm) == .unknown)
        #expect(await cache.state(for: vm) == .transportFailed)
        #expect(await cache.size(for: vm) == nil)
        #expect(await cache.state(for: vm) == .transportFailed)
        #expect(await cache.size(for: vm) == .known(2048))
        #expect(await cache.state(for: vm) == .answered(.known(2048)))
        #expect(await cache.size(for: vm) == .known(2048))
        #expect(await requests.counts[vm.target] == 3)
    }

}
