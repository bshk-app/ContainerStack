import ContainerStackCore
import Foundation

extension DashboardMetricsModel {
    func presentation(runtime: RuntimeState, inventoryError: String? = nil) -> ResourceDashboardState {
        let accounting = disk.snapshot.map {
            DashboardDiskAccounting(
                snapshot: $0.usage, containers: inventory.containers,
                references: inventory.references(builders: builders, host: host), publishedVolumes: inventory.volumes)
        }
        let consumers = inventory.consumers(
            builders: builders, host: host, diskBytes: accounting?.containerBytes ?? [:], guest: guestMeasurements)
        let count = consumers.runningVMCount
        let helperCount = consumers.runningHelperCount
        let rootKnown = host != nil
        let idleConfirmed = runtime == .running && host?.complete == true && consumers.inventoryComplete
        let layout: ResourceDashboardState.Layout
        if !runtime.isHealthy {
            layout = .offline
        } else if idleConfirmed && count == 0 {
            layout = .idle
        } else if idleConfirmed && count == helperCount {
            layout = .helpers
        } else {
            layout = .busy(budgets(consumers))
        }
        let running = consumers.running(sortedBy: .cpu)
        let displayedRows = rowLayout(running, layout: layout)
        let stopped = consumers.stopped
        let helperNote =
            helperCount == 0
            ? nil
            : "DNS helpers resolve container names and run until their network is removed."
                + " For a stack, use docker compose down. It also removes its containers."
        return ResourceDashboardState(
            layout: layout, strip: strip(runtime, layout: layout, consumers: consumers), running: displayedRows,
            runningSummary: runningSummary(count: count, helpers: helperCount),
            stopped: stopped.map { projectRow($0, stopped: true) },
            stoppedSummary: stopped.isEmpty ? "No stopped containers or clusters" : "",
            disk: diskPresentation(accounting, runtime: runtime, layout: layout), showsHeld: rootKnown,
            showsCache: consumers.metrics.guest.labels == .excludingFileCache,
            helperNote: helperNote, inventoryError: inventoryError)
    }

    private var guestMeasurements: [DashboardVM: DashboardConsumerMeasurement] {
        let nodes = Set((inventory.nodes ?? []).map(\.id))
        return Dictionary(
            uniqueKeysWithValues: targets.map { vm in
                let sample = round?.measurements[vm]
                var rates = sample?.rates ?? .unavailable
                if nodes.contains(vm.target.expectedDockerID) {
                    rates.rxBytesPerSecond = nil
                    rates.txBytesPerSecond = nil
                }
                return (
                    vm,
                    DashboardConsumerMeasurement(
                        rates: rates,
                        memory: .init(
                            usage: sample?.stats?.memoryUsage, fileCache: sample?.stats?.fileCache,
                            size: sizes[vm] ?? .unknown))
                )
            })
    }

    private func budgets(_ consumers: DashboardConsumers) -> ResourceDashboardBudgets {
        let metrics = consumers.metrics
        let rows = consumers.running(sortedBy: .cpu)
        let missing = rows.flatMap(Self.missingCPU)
        let now = sources.now()
        var pointsByAge: [Int: ResourceDashboardBudgets.ChartPoint] = [:]
        for point in round?.history ?? [] {
            let age = Int(max(0, (now - point.time).components.seconds))
            pointsByAge[age] = .init(secondsAgo: age, cores: point.cores)
        }
        let points = pointsByAge.values.sorted { $0.secondsAgo > $1.secondsAgo }
        let hostMemory = sources.hostMemory()
        let guest = metrics.guest
        let members = Array(targets)
        let configured = DashboardMemory.commitment(
            sizes: members.map { sizes[$0] ?? .unknown }
                + Array(
                    repeating: .unknown,
                    count: max(0, consumers.runningVMCount - consumers.runningHelperCount - members.count)),
            hostBytes: hostMemory)
        let missingHeld = Array(
            Set(
                (host?.missing ?? [])
                    + rows.flatMap(Self.missingHeld)
            )
        ).sorted()
        let memory = ResourceDashboardBudgets.Memory(
            host: hostMemory ?? 0, held: heldTotal(consumers), rootKnown: host != nil, missing: missingHeld,
            used: Self.value(guest.usedBytes, complete: guest.usageComplete),
            cache: Self.value(guest.fileCacheBytes, complete: guest.usageComplete),
            configured: Self.value(metrics.configured.bytes, complete: configured.unknownCount == 0),
            measuring: round == nil && !targets.isEmpty,
            helperCoverage: consumers.runningHelperCount == 0 ? nil : "DNS helpers: held memory only",
            warning: Self.commitmentWarning(configured),
            sizeNote: consumers.runningHelperCount == 0
                ? nil : "VM sizes and cstack doctor exclude each DNS helper’s 256 MB.")
        return ResourceDashboardBudgets(
            cpu: .init(hostCores: sources.hostCores, used: metrics.cpuCores, missing: missing, points: points),
            memory: memory)
    }

    private static func commitmentWarning(_ commitment: DashboardMemory.Commitment) -> String? {
        switch commitment.band {
        case .approaching: "VM sizes approach host memory capacity."
        case .high: "VM sizes could put this Mac under memory pressure."
        case .within, .notMeasured: nil
        }
    }

    private static func missingCPU(_ row: DashboardConsumerRow) -> [String] {
        guard !row.children.isEmpty else {
            return row.runningVMCount > row.runningHelperCount && !row.metrics.cpuComplete ? [row.name] : []
        }
        return row.children.flatMap(missingCPU)
    }

    private static func missingHeld(_ row: DashboardConsumerRow) -> [String] {
        guard !row.children.isEmpty else {
            return row.runningVMCount > 0 && !row.metrics.heldComplete ? [row.name] : []
        }
        return row.children.flatMap(missingHeld)
    }

    private func strip(
        _ runtime: RuntimeState, layout: ResourceDashboardState.Layout, consumers: DashboardConsumers
    ) -> ResourceDashboardStrip? {
        if case .idle = layout {
            return .init(
                title: "No VMs are running", detail: "No CPU is used, and no memory is held on this Mac.",
                icon: .circleCheck)
        }
        if case .helpers = layout {
            let count = consumers.runningHelperCount
            let held = heldTotal(consumers)
            let detail = held.map { "hold \($0.memory) on this Mac." } ?? "have unavailable held memory."
            let subject = count == 1 ? "1 DNS helper VM still" : "\(count) DNS helper VMs still"
            let predicate = count == 1 ? detail.replacingOccurrences(of: "hold ", with: "holds ") : detail
            return .init(title: "No containers are running. \(subject) \(predicate)", icon: .info)
        }
        guard runtime != .running else { return nil }
        if case .offline = runtime, consumers.runningVMCount > 0, let held = heldTotal(consumers) {
            let count = consumers.runningVMCount
            let found = count == 1 ? "1 VM still runs and holds" : "\(count) VMs still run and hold"
            return .init(runtime: runtime, survivingVMs: "\(found) \(held.memory) on this Mac.")
        }
        return .init(runtime: runtime)
    }

    private func runningSummary(count: Int, helpers: Int) -> String {
        if count == 0 { return "" }
        if helpers == 0 { return count == 1 ? "1 VM" : "\(count) VMs" }
        if helpers == count { return count == 1 ? "1 VM, a DNS helper" : "\(count) VMs, all DNS helpers" }
        return "\(count) VMs, \(helpers) of them DNS helpers"
    }

    private func heldTotal(_ consumers: DashboardConsumers) -> ResourceDashboardValue? {
        guard let host else { return nil }
        if consumers.runningVMCount == 0, host.complete { return .init(bytes: 0) }
        return Self.value(
            consumers.metrics.heldBytes.flatMap(Int64.init(exactly:)),
            complete: consumers.metrics.heldComplete && host.complete)
    }

    private func rowLayout(
        _ rows: [DashboardConsumerRow], layout: ResourceDashboardState.Layout
    ) -> [ResourceDashboardRow] {
        if case .helpers = layout {
            return rows.flatMap { row -> [ResourceDashboardRow] in
                if row.kind == .dnsHelper { return [projectRow(row)] }
                return row.children.filter { $0.kind == .dnsHelper }.map { projectRow($0, stack: row.name) }
            }
        }
        return rows.map { projectRow($0) }
    }

    private func projectRow(
        _ row: DashboardConsumerRow, cluster: String? = nil, stack: String? = nil, stopped: Bool = false
    ) -> ResourceDashboardRow {
        let metrics = row.metrics
        let containerID = row.id.hasPrefix("container:") ? String(row.id.dropFirst("container:".count)) : nil
        let vm = targets.first { $0.target.expectedDockerID == containerID }
        let sample = vm.flatMap { round?.measurements[$0] }
        let size = vm.flatMap { sizes[$0] } ?? metrics.configured.bytes.map(DashboardMemory.Size.known) ?? .unknown
        var result = ResourceDashboardRow(
            id: row.id, name: row.name, subtitle: subtitle(row, cluster: cluster),
            target: rowTarget(row, cluster: cluster, containerID: containerID),
            children: row.children.map {
                projectRow(
                    $0, cluster: row.kind == .cluster ? row.name : nil,
                    stack: row.kind == .compose ? row.name : nil, stopped: stopped)
            },
            stats: statsState(row, sample: sample),
            cpu: metrics.cpuCores,
            held: Self.value(metrics.heldBytes.flatMap(Int64.init(exactly:)), complete: metrics.heldComplete),
            heldUnreadable: row.runningVMCount > 0 && !metrics.heldComplete,
            used: Self.value(metrics.guest.usedBytes, complete: metrics.guest.usageComplete),
            guestBar: metrics.guest.bar, size: size, network: Self.transfer(metrics.network),
            networkUnmeasured: row.kind == .cluster, io: Self.transfer(metrics.block),
            partialCPU: !metrics.cpuComplete,
            nearLimit: row.children.isEmpty
                && DashboardMemory.Member(
                    usage: sample?.stats?.memoryUsage, fileCache: sample?.stats?.fileCache, size: size
                ).isNearLimit,
            stop: stopInstruction(row, stack: stack), disk: row.diskBytes)
        if stopped {
            result.contents = stoppedContents(row)
            result.children = []
        }
        if row.kind == .other { result.otherVMs = otherVMs() }
        return result
    }

    private func otherVMs() -> [ResourceDashboardRow.OtherVM] {
        let represented = Set(targets.map(\.target.requestName)).union(
            (host?.helpers ?? []).filter(\.running).map(\.name))
        return (host?.held ?? [:]).keys.filter { !represented.contains($0) }.sorted().map {
            .init(id: $0, held: host?.held[$0]?.bytes.flatMap(Int64.init(exactly:)))
        }
    }

    private func statsState(
        _ row: DashboardConsumerRow, sample: DashboardMeasurement?
    ) -> ResourceDashboardRow.Stats {
        switch row.kind {
        case .dnsHelper, .identifying: return .helper
        case .other: return .unmatched
        default:
            if row.metrics.guest.usedBytes != nil || sample?.stats != nil { return .measured }
            if row.runningVMCount == 0 { return .measured }
            if sample?.retryAt != nil || (!row.children.isEmpty && round != nil) { return .failed }
            return .measuring
        }
    }

    private func subtitle(_ row: DashboardConsumerRow, cluster: String?) -> String? {
        switch row.kind {
        case .standalone, .buildx, .appleBuilder: row.image
        case .compose: "Stack · \(row.runningContainerCount) of \(row.containerCount) containers running"
        case .cluster: cluster == nil ? "Cluster · \(row.containerCount) nodes" : row.image
        case .shared: "\(row.sessionCount ?? 0) running sessions"
        case .dnsHelper: row.networkLabel
        case .identifying, .other: nil
        }
    }

    private func stoppedContents(_ row: DashboardConsumerRow) -> String? {
        switch row.kind {
        case .compose:
            "\(row.containerCount) containers" + (row.hasRunningHelper ? ", DNS helper runs" : "")
        case .cluster: "\(row.containerCount) nodes"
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
