import ContainerStackCore
import Foundation

extension DashboardMetricsModel {
    func presentation(runtime: RuntimeState, inventoryError: String? = nil) -> ResourceDashboardState {
        let canReadStats = Runtime(state: runtime).canReadSocket
        let localHost = !runtime.isHealthy || canReadStats || hasCurrentHost || hasRetainedHost ? displayHost : nil
        let diskInventory = runtime.isHealthy ? inventory.forDiskCoverage : DashboardMetricsInventory()
        let references = diskInventory.references(builders: runtime.isHealthy ? builders : nil, host: localHost)
        let accounting = disk.snapshot.map {
            DashboardDiskAccounting(
                snapshot: $0.usage, containers: diskInventory.containers,
                references: references, publishedVolumes: diskInventory.volumes)
        }
        let consumers = inventory.consumers(
            builders: builders, host: localHost, diskBytes: accounting?.containerBytes ?? [:],
            guest: canReadStats ? guestMeasurements : [:])
        let count = consumers.runningVMCount
        let helperCount = consumers.runningHelperCount
        let rootKnown = localHost != nil
        let quietInventory =
            runtime == .running && localHost?.complete == true && consumers.inventoryComplete
            && inventory.failedLists.isEmpty
        let quietConfirmed =
            quietInventory && (hasCurrentHost || hasRetainedHost)
            && (hasCurrentBuilders || hasRetainedBuilders)
        let layout: ResourceDashboardState.Layout
        if !runtime.isHealthy {
            layout = .offline
        } else if quietConfirmed && count == 0 {
            layout = .idle
        } else if quietConfirmed && count == helperCount {
            layout = .helpers
        } else {
            layout = .busy(budgets(consumers, rootKnown: rootKnown, canReadStats: canReadStats))
        }
        let running = consumers.running(sortedBy: .cpu)
        let displayedRows = rowLayout(
            running, layout: layout, canReadStats: canReadStats, unreadable: Set(localHost?.missing ?? []))
        let stopped = consumers.stopped
        let helperNote = helperCount == 0 ? nil : DashboardCopy.helperNote
        return ResourceDashboardState(
            layout: layout, strip: strip(runtime, layout: layout, consumers: consumers), running: displayedRows,
            runningSummary: DashboardCopy.vmCount(count, helpers: helperCount),
            stopped: stopped.map { projectRow($0, canReadStats: canReadStats, stopped: true) },
            stoppedSummary: stoppedSummary(stopped),
            disk: diskPresentation(
                accounting, unusedImages: references.unusedImages(diskInventory.images), runtime: runtime,
                layout: layout), showsHeld: rootKnown,
            showsCache: consumers.metrics.guest.labels == .excludingFileCache,
            helperNote: helperNote, inventoryError: inventoryError)
    }

    private var guestMeasurements: [DashboardVM: DashboardConsumerMeasurement] {
        let nodes = Set((inventory.nodes ?? []).map(\.id))
        let byTarget = Dictionary(grouping: targets, by: \.target)
        return Dictionary(
            uniqueKeysWithValues: observedTargets.map { observed in
                let vm = byTarget[observed.target]?.first ?? observed
                let sample = round?.measurements[vm]
                var rates = sample?.rates ?? .unavailable
                if nodes.contains(vm.target.expectedDockerID) {
                    rates.rxBytesPerSecond = nil
                    rates.txBytesPerSecond = nil
                }
                return (
                    observed,
                    DashboardConsumerMeasurement(
                        rates: rates,
                        memory: .init(
                            usage: sample?.stats?.memoryUsage, fileCache: sample?.stats?.fileCache,
                            size: sizes[vm] ?? .unknown))
                )
            })
    }

    private func budgets(
        _ consumers: DashboardConsumers, rootKnown: Bool, canReadStats: Bool
    ) -> ResourceDashboardBudgets {
        let metrics = consumers.metrics
        let rows = consumers.running(sortedBy: .cpu)
        let missing = rows.flatMap(missingCPU)
        let now = chartTime ?? sources.now()
        var pointsByAge: [Int: ResourceDashboardBudgets.ChartPoint] = [:]
        for point in round?.history ?? [] {
            let elapsed = now - point.time
            guard elapsed <= .seconds(300) else { continue }
            let age = Int(max(0, elapsed.components.seconds))
            pointsByAge[age] = .init(secondsAgo: age, cores: point.cores)
        }
        let points = pointsByAge.values.sorted { $0.secondsAgo > $1.secondsAgo }
        let hostMemory = sources.hostMemory()
        let guest = metrics.guest
        let members = canReadStats ? Array(targets) : []
        let hasStatsTargets = !members.isEmpty
        let awaitingContainerList = canReadStats && !inventory.hasContainerListOutcome
        let expectsStats = awaitingContainerList || hasStatsTargets
        let unknownInventory = inventory.containers == nil || inventory.nodes == nil || builders == nil
        let unmeasured = max(
            unknownInventory ? 1 : 0, consumers.runningVMCount - consumers.runningHelperCount - members.count)
        let configured = DashboardMemory.commitment(
            sizes: members.map { sizes[$0] ?? .unknown } + Array(repeating: .unknown, count: unmeasured),
            hostBytes: hostMemory)
        let configuredBytes: Int64? = metrics.configured.bytes.flatMap {
            $0 == 0 && configured.unknownCount > 0 ? nil : $0
        }
        let missingHeld = rows.flatMap { row -> [(id: String, name: String)] in
            if row.kind == .other {
                return otherVMs().filter { $0.held == nil }.map { ("other:\($0.id)", $0.id) }
            }
            return Self.missingHeld(row)
        }
        let missingNames = Dictionary(missingHeld.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            .values.sorted()
        let memory = ResourceDashboardBudgets.Memory(
            host: hostMemory ?? 0, held: rootKnown ? heldTotal(consumers) : nil, rootKnown: rootKnown,
            missing: rootKnown ? missingNames : [],
            used: Self.value(guest.usedBytes, complete: guest.usageComplete),
            cache: Self.value(guest.fileCacheBytes, complete: guest.usageComplete),
            configured: Self.value(configuredBytes, complete: configured.unknownCount == 0),
            measuring: awaitingContainerList || (hasStatsTargets && (round?.measurements.isEmpty ?? true)),
            helperCoverage: consumers.runningHelperCount == 0 ? nil : DashboardCopy.helperCoverage,
            warning: DashboardCopy.commitmentWarning(configured.band),
            sizeNote: consumers.runningHelperCount == 0 ? nil : DashboardCopy.helperSizeNote,
            withoutLimitNote: DashboardCopy.withoutLimit(configured.measured.containersWithoutLimit),
            commitmentBand: configured.band)
        return ResourceDashboardBudgets(
            cpu: .init(
                hostCores: sources.hostCores, used: metrics.cpuCores, missing: missing, points: points,
                hasSample: hasStatsTargets && allStatsFailed, expectsStats: expectsStats),
            memory: memory)
    }

    private var allStatsFailed: Bool {
        guard !targets.isEmpty, let round else { return false }
        return targets.allSatisfy {
            guard let sample = round.measurements[$0] else { return false }
            return sample.stats == nil && sample.retryAt != nil
        }
    }

    private func missingCPU(_ row: DashboardConsumerRow) -> [String] {
        if row.kind == .other { return otherVMs().map(\.id) }
        guard !row.children.isEmpty else {
            return row.runningVMCount > row.runningHelperCount && !row.metrics.cpuComplete ? [row.name] : []
        }
        return row.children.flatMap(missingCPU)
    }

    private static func missingHeld(_ row: DashboardConsumerRow) -> [(id: String, name: String)] {
        guard row.children.isEmpty else { return row.children.flatMap(missingHeld) }
        guard row.runningVMCount > 0, !row.metrics.heldComplete else { return [] }
        let name =
            row.kind == .dnsHelper
            ? ["DNS helper", row.networkLabel].compactMap { $0 }.joined(separator: " · ")
            : row.name
        return [(row.id, name)]
    }

    private func strip(
        _ runtime: RuntimeState, layout: ResourceDashboardState.Layout, consumers: DashboardConsumers
    ) -> ResourceDashboardStrip? {
        if case .idle = layout { return DashboardCopy.idle }
        if case .helpers = layout {
            return DashboardCopy.helpers(consumers.runningHelperCount, held: heldTotal(consumers))
        }
        guard runtime != .running else { return nil }
        if case .offline = runtime, hasCurrentHost, inventory.failedLists.isEmpty, consumers.runningVMCount > 0,
            let held = heldTotal(consumers)
        {
            return .init(runtime: runtime, survivingVMs: DashboardCopy.survivors(consumers.runningVMCount, held: held))
        }
        return .init(runtime: runtime)
    }

    private func heldTotal(_ consumers: DashboardConsumers) -> ResourceDashboardValue? {
        guard let host else { return nil }
        if consumers.runningVMCount == 0, host.complete { return .init(bytes: 0) }
        return Self.value(
            consumers.metrics.heldBytes.flatMap(Int64.init(exactly:)),
            complete: consumers.metrics.heldComplete && host.complete)
    }

    private func rowLayout(
        _ rows: [DashboardConsumerRow], layout: ResourceDashboardState.Layout, canReadStats: Bool,
        unreadable: Set<String>
    ) -> [ResourceDashboardRow] {
        guard case .helpers = layout else {
            return rows.map { projectRow($0, canReadStats: canReadStats, unreadable: unreadable) }
        }
        return rows.filter { $0.runningHelperCount > 0 }.map {
            projectRow($0, canReadStats: canReadStats, unreadable: unreadable)
        }.sorted {
            left, right in
            let leftGroup = Self.helperRowGroup(left)
            let rightGroup = Self.helperRowGroup(right)
            if leftGroup != rightGroup { return leftGroup < rightGroup }
            return ResourceDashboardRow.namePrecedes(left, right)
        }
    }

    private static func helperRowGroup(_ row: ResourceDashboardRow) -> Int {
        if case .stack = row.target { return 0 }
        return row.stop == .removeNetwork ? 1 : 2
    }

    private func projectRow(
        _ row: DashboardConsumerRow, canReadStats: Bool, cluster: String? = nil, stack: String? = nil,
        stopped: Bool = false, unreadable: Set<String> = []
    ) -> ResourceDashboardRow {
        let metrics = row.metrics
        let containerID = row.id.hasPrefix("container:") ? String(row.id.dropFirst("container:".count)) : nil
        let vm = targets.first { $0.target.expectedDockerID == containerID }
        let sample = vm.flatMap { round?.measurements[$0] }
        let children = row.children.map {
            projectRow(
                $0, canReadStats: canReadStats, cluster: row.kind == .cluster ? row.name : nil,
                stack: row.kind == .compose ? row.name : nil, stopped: stopped, unreadable: unreadable)
        }
        let guestChildren = zip(row.children, children)
            .filter { $0.0.runningVMCount > $0.0.runningHelperCount }.map { $0.1 }
        let configured = canReadStats ? sizeForRow(row, vm: vm, guestChildren: guestChildren) : (.unknown, false)
        let size = configured.size
        let isGroup = row.kind == .compose || (row.kind == .cluster && cluster == nil)
        let externalNetwork =
            row.kind == .dnsHelper && stack == nil
            ? inventory.networks?.first { $0.id == row.networkID } : nil
        let helperName = row.id.hasPrefix("helper:") ? String(row.id.dropFirst("helper:".count)) : nil
        let vmName = vm?.target.requestName ?? helperName
        let others = row.kind == .other ? otherVMs() : []
        let heldUnreadable =
            vmName.map(unreadable.contains) == true
            || children.contains(where: \.heldUnreadable)
            || others.contains { unreadable.contains($0.id) }
        var result = ResourceDashboardRow(
            id: row.id, name: externalNetwork?.name ?? row.name,
            subtitle: stopped
                ? DashboardCopy.stoppedKind(row.kind)
                : externalNetwork.map { _ in "Network · DNS helper" } ?? subtitle(row, cluster: cluster, stack: stack),
            subtitleIsImage: !stopped && row.kind == .standalone && stack == nil && row.image != nil,
            searchImage: containerID == nil ? nil : row.image,
            icon: cluster == nil && stack == nil ? Self.icon(row.kind) : nil,
            target: rowTarget(row, cluster: cluster, containerID: containerID),
            children: children, canReadStats: canReadStats,
            stats: statsState(row, sample: sample, guestChildren: guestChildren),
            cpu: metrics.cpuCores,
            held: Self.value(
                metrics.heldBytes.flatMap(Int64.init(exactly:)),
                complete: metrics.heldComplete && (!isGroup || host?.complete == true)),
            heldUnreadable: heldUnreadable,
            used: Self.value(metrics.guest.usedBytes, complete: metrics.guest.usageComplete),
            guestBar: metrics.guest.bar, size: size, partialSize: configured.partial,
            network: Self.transfer(metrics.network),
            networkUnmeasured: row.kind == .cluster, io: Self.transfer(metrics.block),
            partialCPU: !metrics.cpuComplete,
            nearLimit: row.children.isEmpty
                && DashboardMemory.Member(
                    usage: sample?.stats?.memoryUsage, fileCache: sample?.stats?.fileCache, size: size
                ).isNearLimit,
            stop: stopInstruction(row, stack: stack), disk: row.diskBytes, otherVMs: others)
        if stopped {
            result.contents = stoppedContents(row)
            result.memberSearchImages = row.children.compactMap(\.image)
            result.children = []
        }
        return result
    }

    private func otherVMs() -> [ResourceDashboardRow.OtherVM] {
        let represented = Set(targets.map(\.target.requestName)).union(
            (host?.helpers ?? []).filter(\.running).map(\.name))
        let held = displayHost?.held ?? [:]
        return held.keys.filter { !represented.contains($0) }.sorted().map {
            .init(id: $0, held: held[$0]?.bytes.flatMap(Int64.init(exactly:)))
        }
    }

    private func sizeForRow(
        _ row: DashboardConsumerRow, vm: DashboardVM?, guestChildren: [ResourceDashboardRow]
    ) -> (size: DashboardMemory.Size, partial: Bool) {
        if let vm { return (sizes[vm] ?? .unknown, false) }
        guard !guestChildren.isEmpty else { return (.unknown, false) }
        if guestChildren.allSatisfy({ $0.size == .withoutLimit }) { return (.withoutLimit, false) }
        let subtotal = row.metrics.configured
        guard let bytes = subtotal.bytes, bytes > 0 else { return (.unknown, false) }
        return (.known(bytes), !subtotal.complete)
    }

    private func statsState(
        _ row: DashboardConsumerRow, sample: DashboardMeasurement?, guestChildren: [ResourceDashboardRow]
    ) -> ResourceDashboardRow.Stats {
        switch row.kind {
        case .dnsHelper, .identifying: return .helper
        case .other: return .unmatched
        default:
            if row.runningVMCount == 0 { return .notRunning }
            if row.runningVMCount == row.runningHelperCount { return .helper }
            if row.metrics.guest.usedBytes != nil || sample?.stats != nil
                || guestChildren.contains(where: { $0.stats == .measured })
            {
                return .measured
            }
            if sample?.retryAt != nil || (!guestChildren.isEmpty && guestChildren.allSatisfy({ $0.stats == .failed })) {
                return .failed
            }
            return .measuring
        }
    }

    private static func icon(_ kind: DashboardConsumerKind) -> Lucide {
        switch kind {
        case .compose: .layers
        case .cluster, .dnsHelper: .network
        case .buildx, .appleBuilder: .package
        case .standalone, .shared, .other, .identifying: .container
        }
    }

    private func subtitle(_ row: DashboardConsumerRow, cluster: String?, stack: String?) -> String? {
        switch row.kind {
        case .standalone: stack == nil ? row.image : nil
        case .buildx, .appleBuilder: DashboardCopy.runningBuilder
        case .compose: DashboardCopy.runningStack(containers: row.containerCount, running: row.runningContainerCount)
        case .cluster: cluster == nil ? DashboardCopy.runningCluster(nodes: row.containerCount) : nil
        case .shared: DashboardCopy.sharedVM(sessions: row.sessionCount ?? 0)
        case .dnsHelper: row.networkLabel
        case .identifying: nil
        case .other: DashboardCopy.otherVMs(row.runningVMCount)
        }
    }

    private func stoppedSummary(_ rows: [DashboardConsumerRow]) -> String {
        DashboardCopy.stoppedSummary(
            containers: rows.filter { [.standalone, .shared, .compose].contains($0.kind) }
                .reduce(0) { $0 + $1.containerCount },
            builders: rows.count { $0.kind == .buildx || $0.kind == .appleBuilder },
            clusters: rows.count { $0.kind == .cluster })
    }

    private func stoppedContents(_ row: DashboardConsumerRow) -> String? {
        switch row.kind {
        case .compose:
            DashboardCopy.stoppedStack(count: row.containerCount, helperRuns: row.hasRunningHelper)
        case .cluster:
            DashboardCopy.clusterContents(
                nodes: row.containerCount,
                version: inventory.clusters?.first { $0.name == row.name }?.kubernetesVersion)
        case .buildx, .appleBuilder: DashboardCopy.count(1, of: "container")
        default: row.image
        }
    }

    private func rowTarget(
        _ row: DashboardConsumerRow, cluster: String?, containerID: String?
    ) -> ResourceDashboardTarget? {
        switch row.kind {
        case .standalone, .buildx, .shared: containerID.map(ResourceDashboardTarget.container)
        case .compose: .stack(row.name)
        case .cluster: cluster.map { .node(cluster: $0, name: row.name) } ?? .cluster(row.name)
        case .appleBuilder: .appleBuilder
        case .dnsHelper: row.networkID.map(ResourceDashboardTarget.network)
        case .identifying, .other: nil
        }
    }

    private func stopInstruction(
        _ row: DashboardConsumerRow, stack: String?
    ) -> ResourceDashboardRow.StopInstruction? {
        guard row.kind == .dnsHelper, let networkID = row.networkID else { return nil }
        guard inventory.networks?.contains(where: { $0.id == networkID }) == true else {
            return .unavailable(networkID: networkID)
        }
        return stack == nil ? .removeNetwork : .compose
    }

    private static func transfer(_ total: DashboardTransferTotal) -> ResourceDashboardValue? {
        value(total.bytesPerSecond.flatMap { Int64(exactly: $0.rounded()) }, complete: total.isComplete)
    }

    private static func value(_ bytes: Int64?, complete: Bool) -> ResourceDashboardValue? {
        bytes.map { .init(bytes: $0, partial: !complete) }
    }
}
