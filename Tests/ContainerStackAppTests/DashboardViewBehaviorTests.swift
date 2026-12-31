import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardViewBehaviorTests {
    @Test func cpuChartReadoutUsesWholeSecondsForMarkAccessibilityAndHover() {
        let points: [ResourceDashboardBudgets.ChartPoint] = [
            .init(secondsAgo: 12.3456, cores: 1.67),
            .init(secondsAgo: 92.4, cores: nil),
            .init(secondsAgo: 0.9, cores: 0),
        ]
        #expect(points.map(\.readout) == ["1.7 cores · 12 s ago", "No complete sample · 92 s ago", "0.0 cores · now"])
    }

    @Test(arguments: Array(0...10))
    func subsecondCPUGapsSplitTheLineAtEveryFrameOffset(offset: Int) {
        let now = Duration.milliseconds(15_000 + offset * 100)
        let history: [(Duration, Double?)] = [
            (now, 1), (now - .milliseconds(9_700), nil), (now - .seconds(10), 2), (now - .seconds(15), 3),
        ]
        let points = ResourceDashboardBudgets.CPU.chartPoints(history)
        #expect(points.compactMap(\.cores) == [1, 2, 3])
        #expect(Set(points.map(\.id)).count == points.count)
        let segments = ResourceDashboardBudgets.CPU.segments(points)
        #expect(segments.map { $0.compactMap(\.cores) } == [[1], [2, 3]])
    }

    @Test func aCPUGapAtTheExactSampleTimeStillTakesPrecedence() {
        let points = ResourceDashboardBudgets.CPU.chartPoints([(.seconds(5), 1), (.seconds(5), nil)])
        #expect(points.count == 1)
        #expect(points.first?.secondsAgo == 5)
        #expect(points.first?.cores == nil)
    }

    @Test(arguments: [50, 7, 3, 200])
    func cpuChartHoverFollowsTheGapBeforeChoosingTheNearestPoint(age: Int) throws {
        let points: [ResourceDashboardBudgets.ChartPoint] = [
            .init(secondsAgo: 100, cores: 1), .init(secondsAgo: 95, cores: nil),
            .init(secondsAgo: 5, cores: 2), .init(secondsAgo: 0, cores: 3),
        ]
        var hover = DashboardChartHover()
        hover.move(to: -Double(age))
        let point = try #require(hover.point(in: points))
        switch age {
        case 50, 7:
            #expect(point.secondsAgo == Double(age))
            #expect(point.cores == nil)
        case 3:
            #expect(point.secondsAgo == 5)
            #expect(point.cores == 2)
        default:
            #expect(point.secondsAgo == 100)
            #expect(point.cores == 1)
        }
    }

    @Test(arguments: [(2, 1, "2 VMs, 1 of them a DNS helper"), (4, 2, "4 VMs, 2 of them DNS helpers")])
    func mixedVMCountUsesSingularAndPluralHelperCopy(count: Int, helpers: Int, expected: String) {
        #expect(DashboardCopy.vmCount(count, helpers: helpers) == expected)
    }

    @Test(arguments: [(1, "Its"), (2, "Their")])
    func survivorCopyUsesThePronounForTheVMCount(count: Int, pronoun: String) {
        let detail = DashboardCopy.survivors(count, held: .init(bytes: 645 * 1024 * 1024))
        #expect(detail.hasSuffix("\(pronoun) CPU use is not known."))
    }

    @Test func searchDisclosureCanCollapseAndExpandIndependently() {
        let disclosure = DashboardDisclosure()
        #expect(!disclosure.expanded("parent", default: false, searching: false))
        #expect(disclosure.expanded("parent", default: true, searching: true))
        disclosure.set(false, for: "parent", searching: true)
        #expect(!disclosure.expanded("parent", default: true, searching: true))
        disclosure.set(true, for: "parent", searching: true)
        #expect(disclosure.expanded("parent", default: true, searching: true))
        #expect(!disclosure.expanded("parent", default: false, searching: false))
        disclosure.set(true, for: "parent", searching: false)
        disclosure.resetSearch()
        #expect(disclosure.expanded("parent", default: false, searching: false))
    }
    @Test func searchInheritsOrdinaryDisclosureUntilTheUserOverridesIt() {
        let disclosure = DashboardDisclosure()
        let row = ResourceDashboardRow(id: "parent", name: "parent")
        disclosure.set(true, for: row.id, searching: false)
        #expect(disclosure.expanded(row, searching: true))
        disclosure.set(false, for: row.id, searching: true)
        #expect(!disclosure.expanded(row, searching: true))
        #expect(disclosure.expanded(row, searching: false))
    }

    @Test func measuringRowsDoNotDrawAnOldCPUBar() {
        let row = ResourceDashboardRow(id: "worker", name: "worker", stats: .measuring, cpu: 2)
        #expect(row.displayedCPU == nil)
        #expect(row.cpuText == "Measuring")
    }

    @Test func unknownBudgetNumbersHaveNoAffixes() {
        for bytes: Int64? in [nil, -1] {
            let disk = DashboardDiskNumber(bytes: bytes).number
            let memory = ResourceDashboardBudgetBand.hostMemoryNumber(
                bytes.map { .init(bytes: $0, partial: true) }, hostBytes: 32 * 1024 * 1024 * 1024)
            for number in [disk, memory] {
                #expect(number.value == "—")
                #expect(number.prefix == nil)
                #expect(number.suffix == nil)
            }
        }
    }

    @Test func memoryHeadlineKeepsOneDecimalForGBAndWholeMB() {
        let gib = Int64(1) << 30
        let mib = Int64(1) << 20
        let exact = ResourceDashboardBudgetBand.hostMemoryNumber(.init(bytes: gib), hostBytes: 16 * gib)
        let rising = ResourceDashboardBudgetBand.hostMemoryNumber(.init(bytes: gib + 100 * mib), hostBytes: 16 * gib)
        let smaller = ResourceDashboardBudgetBand.hostMemoryNumber(.init(bytes: 896 * mib), hostBytes: 16 * gib)
        let noHost = ResourceDashboardBudgetBand.hostMemoryNumber(.init(bytes: gib), hostBytes: 0)

        #expect(exact.value == "1.0")
        #expect(exact.suffix == "of 16 GB host memory")
        #expect(rising.value == "1.1")
        #expect(smaller.value == "896 MB")
        #expect(noHost.value == "1.0 GB")
    }

    @Test func memorySortUsesCurrentWorkingMemoryAndPutsUnknownLast() {
        let small = ResourceDashboardRow(id: "small", name: "small", used: .init(bytes: 32))
        let large = ResourceDashboardRow(id: "large", name: "large", used: .init(bytes: 96))
        let failed = ResourceDashboardRow(id: "failed", name: "failed", stats: .failed, used: .init(bytes: 200))
        #expect(
            ResourceDashboardTable.ordered([small, failed, large], by: .memory).map(\.id)
                == ["large", "small", "failed"])
    }

    @Test func dashboardCopyMatchesIdleAndOfflineStates() {
        let amount = ResourceDashboardValue(bytes: 794 * 1024 * 1024)
        #expect(DashboardCopy.idle.title == "No VMs are running")
        #expect(
            DashboardCopy.helpers(3, held: amount).title
                == "No containers are running. 3 DNS helper VMs still hold 794 MB on this Mac.")
        #expect(DashboardCopy.vmCount(3, helpers: 3) == "3 VMs, all DNS helpers")
        #expect(
            DashboardCopy.survivors(2, held: amount)
                == "2 VMs still run and hold 794 MB on this Mac. Their CPU use is not known.")
        #expect(
            DashboardCopy.helperNote
                == "DNS helpers resolve container names and run until their network is removed."
                + " For a stack, use docker compose down. It also removes its containers.")
    }
    @Test func orderedRowsKeepUnknownsAndHelpersAfterMeasuredMembers() {
        let helper = ResourceDashboardRow(id: "helper", name: "helper", stats: .helper, held: .init(bytes: 100))
        let vm = ResourceDashboardRow(id: "vm", name: "vm", cpu: 1, held: .init(bytes: 50))
        let unknown = ResourceDashboardRow(id: "unknown", name: "unknown")
        let other = ResourceDashboardRow(id: "other", name: "Other", stats: .unmatched, cpu: 100)
        let rows = [helper, vm, other, unknown]
        #expect(ResourceDashboardTable.ordered(rows, by: .cpu).map(\.id) == ["vm", "unknown", "helper", "other"])
        #expect(ResourceDashboardTable.ordered(rows, by: .held).map(\.id) == ["helper", "vm", "unknown", "other"])
        #expect(
            ResourceDashboardTable.ordered(rows, by: .held, keepHelpersLast: true).map(\.id)
                == ["vm", "unknown", "helper", "other"])
    }
    @Test func chartGapsSeparateSegmentsAndDiskBarsUseTheLargestItem() {
        let points: [ResourceDashboardBudgets.ChartPoint] = [
            .init(secondsAgo: 0, cores: 4), .init(secondsAgo: 5, cores: nil), .init(secondsAgo: 10, cores: 2),
        ]
        #expect(ResourceDashboardBudgets.CPU.segments(points).map { $0.map(\.secondsAgo) } == [[10], [0]])
        let entries = [
            ResourceDashboardDisk.Item(name: "smaller", bytes: 40, target: nil),
            ResourceDashboardDisk.Item(name: "largest", bytes: 80, target: nil),
        ]
        #expect(DashboardDiskItems.fraction(40, largest: DashboardDiskItems.largestSize(in: entries)) == 0.5)
        #expect(DashboardDiskItems.fraction(nil, largest: 80) == 0)
        #expect(DashboardDiskItems.fraction(0, largest: 0) == 0)
    }
    @Test func diskIDsDistinguishVolumeAndContainerWithTheSameName() {
        let volume = ResourceDashboardDisk.Item(name: "state", bytes: 42, note: nil, target: .volume("state"))
        let container = ResourceDashboardDisk.Item(name: "state", bytes: 52, note: nil, target: .container("state"))
        #expect(volume.id != container.id)
    }
    @Test func onlyInitialCPUIsMeasuring() {
        let budget = ResourceDashboardBudgets.CPU(hostCores: 8, used: nil)
        #expect(budget.statusText == "Measuring")
        var failed = budget
        failed.hasSample = true
        #expect(failed.statusText == "No data")
    }
    @Test func firstReplyUsesPlaceholdersUntilRatesAreMeasured() {
        let row = ResourceDashboardRow(id: "vm", name: "vm", used: .init(bytes: 24))
        #expect(row.memoryText.contains("24 B"))
        #expect(row.cpuText == "Measuring")
        #expect(row.transferText(.network) == "—")
        #expect(row.transferText(.io) == "—")
    }
    @Test func unknownAndNegativeSizesHaveNoQualifiers() {
        let item = ResourceDashboardDisk.Item(name: "size", bytes: nil, note: nil, target: nil)
        #expect(item.sizeText == "—")
        #expect(ResourceDashboardFormat.rate(-1) == "—")
        let row = ResourceDashboardRow(
            id: "vm", name: "vm", held: .init(bytes: -1, partial: true),
            network: .init(bytes: -1, partial: true))
        #expect(row.heldText == "—")
        #expect(row.transferText(.network) == "—")
    }
    @Test func percentagesHaveNoSpaceBeforeTheSign() {
        #expect(ResourceDashboardFormat.percent(0.61) == "61%")
    }
    @Test func resourceRowsHideStaleStatsWhilePreservingHeldAndSize() {
        let row = ResourceDashboardRow(
            id: "vm", name: "vm", stats: .failed, cpu: 1.0,
            held: .init(bytes: 32 * 1024 * 1024), used: .init(bytes: 42 * 1024 * 1024),
            guestBar: DashboardMemory.Member(usage: 4, fileCache: 1, size: .known(8)).measurement.bar,
            size: .known(1024 * 1024 * 1024),
            network: .init(bytes: 123))
        #expect(row.displayedCPU == nil)
        #expect(row.displayedGuestBar == nil)
        #expect(row.cpuText == "No data")
        #expect(row.memoryText == "— / 1 GB")
        #expect(row.heldText == "32 MB")
        #expect(row.transferText(.network) == "—")
    }
    @Test func heldCoverageAndRootDriveVisibleFields() {
        let known = ResourceDashboardBudgets.Memory(host: 32, held: .init(bytes: 1), missing: ["worker"])
        #expect(known.coveredHeld?.partial == true)
        let state = ResourceDashboardState(layout: .helpers, disk: .init(), showsHeld: false)
        #expect(state.helperColumns == [.name, .stop])
    }
    @Test(arguments: [nil, -1, 0, (1 << 30) - 1, (1 << 30) + (1 << 28)] as [Int64?])
    func dashboardUsesTheCoreMemoryFormatter(bytes: Int64?) {
        #expect(ResourceDashboardFormat.memory(bytes) == ByteSize.formattedMemory(bytes))
    }
}
