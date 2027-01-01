import ContainerStackCore
import Foundation

@testable import ContainerStackApp

enum ResourceDashboardFixture: String, CaseIterable {
    case busy, idle, helpers, offline, starting, unknown, degraded, missingStorage, foreignBridge
    case first, second, failed, unreadableHeld, unknownRoot, other, idleUnknownRoot, unavailableHelper,
        offlineWithoutRoot

    var runtime: RuntimeState? {
        switch self {
        case .offline, .offlineWithoutRoot: .offline(RuntimeState.genericFailure)
        case .starting: .starting
        case .unknown: .unknown
        case .degraded: .degraded(networks: [.init(networkName: "shop_default", subnet: "192.168.64.0/24")])
        case .missingStorage: .detached(appRoot: "/tmp/containerstack/runtime")
        case .foreignBridge: .foreignBridge(.init(socketPath: "/var/run/docker.sock"))
        default: nil
        }
    }

    var state: ResourceDashboardState {
        switch self {
        case .idle, .helpers, .unavailableHelper: idleState
        case .idleUnknownRoot:
            .init(
                layout: .busy(
                    .init(
                        cpu: .init(hostCores: 10, used: nil),
                        memory: .init(
                            host: mb(32 * 1024), rootKnown: false, commitmentBand: .notMeasured))),
                disk: Self.disk(busy: true), showsHeld: false)
        case .offline, .offlineWithoutRoot, .unknown, .starting: offlineState
        default: busyState
        }
    }

    private var offlineState: ResourceDashboardState {
        let disk =
            self == .starting || self == .unknown
            ? ResourceDashboardDisk(
                measured: DashboardCopy.diskMeasurement(time: nil, status: DashboardCopy.updating), capacity: gb(994),
                free: gb(31))
            : Self.disk(busy: false, stale: true)
        let survivors =
            self == .offline
            ? DashboardCopy.survivors(2, held: .init(bytes: mb(1741)))
            : nil
        return ResourceDashboardState(
            layout: .offline, strip: runtime.map { .init(runtime: $0, survivingVMs: survivors) }, disk: disk)
    }

    private var idleState: ResourceDashboardState {
        var state = ResourceDashboardState(
            layout: .idle(.idle(hostCores: 10, hostMemory: 32 << 30)), disk: Self.disk(busy: false, idle: self == .idle)
        )
        state.stopped = Self.stopped(helpers: self == .helpers || self == .unavailableHelper)
        state.stoppedSummary = DashboardCopy.stoppedSummary(containers: 11, builders: 2, clusters: 1)
        switch self {
        case .helpers, .unavailableHelper:
            state.layout = .helpers
            state.strip = DashboardCopy.helpers(
                3, held: .init(bytes: mb(self == .helpers ? 794 : 523), partial: self != .helpers))
            state.runningSummary = DashboardCopy.vmCount(3, helpers: 3)
            state.running = Self.idleHelpers(unavailable: self == .unavailableHelper)
        default:
            state.strip = DashboardCopy.idle
        }
        return state
    }

    private var busyState: ResourceDashboardState {
        let groups = runningGroups()
        let extra = self == .other ? [Self.otherVM] : []
        let helpers = self == .unknownRoot ? [] : [Self.helper("proxy", held: 271, standalone: true)]
        let startup = self == .first || self == .second
        let rows = startup ? firstRoundRows(groups + helpers) : groups + helpers + extra
        let count = self == .unknownRoot ? 14 : 17 + extra.count + (startup ? 2 : 0)
        let budgets = budgets(rows)
        return ResourceDashboardState(
            layout: .busy(budgets), strip: runtime.map { .init(runtime: $0) }, running: rows,
            runningSummary: DashboardCopy.vmCount(count, helpers: helpers.isEmpty ? 0 : 3),
            disk: Self.disk(busy: true), showsHeld: self != .unknownRoot,
            helperNote: helpers.isEmpty
                ? nil
                : DashboardCopy.helperNote)
    }

    private func firstRoundRows(_ rows: [ResourceDashboardRow]) -> [ResourceDashboardRow] {
        let added = [
            ResourceDashboardRow(
                id: "helper:socktainer-dns-pending", name: "Identifying VM", icon: .container,
                stats: .helper, held: .init(bytes: 64)),
            ResourceDashboardRow(
                id: "container:standalone", name: "standalone", subtitle: "alpine:3.20", subtitleIsImage: true,
                icon: .container, target: .container("standalone"), stats: self == .first ? .measuring : .measured,
                held: .init(bytes: 64), used: self == .first ? nil : .init(bytes: mb(128))),
        ]
        let byName = Dictionary(uniqueKeysWithValues: (rows + added).map { ($0.name, $0) })
        let order = [
            "Identifying VM", "Image builder", "proxy", "analytics", "buildx_buildkit_containerstack", "dev",
            "mcp-catalog", "shop", "standalone",
        ]
        return order.compactMap { byName[$0] }
    }

    private func budgets(_ rows: [ResourceDashboardRow]) -> ResourceDashboardBudgets {
        let missing = self == .failed ? ["api"] : (self == .other ? ["old-test"] : [])
        let cpu = rows.compactMap(\.cpu).reduce(0, +)
        let held = rows.compactMap { $0.held?.bytes }.reduce(0, +)
        let used = rows.compactMap { $0.used?.bytes }.reduce(0, +)
        let cache = members().flatMap(\.samples).filter { $0.name != "api" || self != .failed }
            .map(\.cache).reduce(0, +)
        let memory = ResourceDashboardBudgets.Memory(
            host: mb(32 * 1024),
            held: self == .unknownRoot ? nil : .init(bytes: held, partial: self == .unreadableHeld),
            rootKnown: self != .unknownRoot, missing: self == .unreadableHeld ? ["postgres"] : [],
            used: self == .first ? nil : .init(bytes: used, partial: !missing.isEmpty),
            cache: self == .first ? nil : .init(bytes: mb(cache), partial: !missing.isEmpty),
            configured: .init(bytes: mb(19 * 1024 + 512), partial: self == .other),
            measuring: self == .first,
            helperCoverage: self == .unknownRoot ? nil : DashboardCopy.helperCoverage,
            warning: DashboardCopy.commitmentWarning(self == .other ? .notMeasured : .approaching),
            sizeNote: self == .unknownRoot ? nil : DashboardCopy.helperSizeNote,
            commitmentBand: self == .other ? .notMeasured : .approaching)
        return ResourceDashboardBudgets(
            cpu: .init(
                hostCores: 10, used: self == .first ? nil : cpu, missing: missing,
                points: history(total: cpu), hasSample: self != .first),
            memory: memory)
    }

    private func history(total: Double) -> [ResourceDashboardBudgets.ChartPoint] {
        var seed = 7
        return (0...60).map { index in
            seed = seed * 16807 % 2_147_483_647
            let bump = (23...35).contains(index) ? 2.1 * sin(Double(index - 22) / 14 * .pi) : 0
            let trend = Double(max(0, index - 48)) / 12 * (total - 1.7)
            let cores = index == 60 ? total : 1.7 + bump + (Double(seed) / 2_147_483_647 - 0.5) * 0.5 + trend
            let gap =
                self == .first || (self == .second && index < 60)
                || ((self == .failed || self == .other) && index >= 57)
            return .init(secondsAgo: Double((60 - index) * 5), cores: gap ? nil : cores)
        }
    }

    private struct Sample {
        var name: String
        var cpu: Double
        var used: Int64
        var cache: Int64
        var size: Int64
        var held: Int64
        var net: Int64
        var io: Int64

        init(
            _ name: String, _ cpu: Double, _ used: Int64, _ cache: Int64, _ size: Int64,
            _ held: Int64, _ net: Int64, _ io: Int64
        ) {
            self.name = name
            self.cpu = cpu
            self.used = used
            self.cache = cache
            self.size = size
            self.held = held
            self.net = net
            self.io = io
        }
    }

    private struct Group {
        var name: String
        var subtitle: String
        var icon: Lucide
        var target: ResourceDashboardTarget
        var samples: [Sample]
        var helper: ResourceDashboardRow?
        var expanded = false
    }

    private func members() -> [Group] {
        [
            Group(
                name: "shop", subtitle: DashboardCopy.runningStack(containers: 5, running: 5), icon: .layers,
                target: .stack("shop"),
                samples: [
                    Sample("api", 1.10, 604, 210, 1024, 1080, 1240, 85),
                    Sample("web", 0.42, 212, 95, 1024, 640, 980, 0),
                    Sample("worker", 0.35, 940, 40, 1024, 1120, 110, 420),
                    Sample("postgres", 0.28, 412, 1490, 2048, 2130, 190, 2600),
                    Sample("redis", 0.03, 48, 9, 512, 350, 45, 12),
                ], helper: Self.helper("shop_default", held: 262), expanded: true),
            Group(
                name: "analytics", subtitle: DashboardCopy.runningStack(containers: 3, running: 3), icon: .layers,
                target: .stack("analytics"),
                samples: [
                    Sample("clickhouse", 0.64, 1331, 560, 2048, 2120, 320, 5400),
                    Sample("collector", 0.06, 96, 30, 512, 410, 300, 0),
                    Sample("grafana", 0.04, 118, 60, 512, 470, 8, 0),
                ], helper: Self.helper("analytics_default", held: 258), expanded: true),
            Group(
                name: "dev", subtitle: DashboardCopy.runningCluster(nodes: 3), icon: .network, target: .cluster("dev"),
                samples: [
                    Sample("dev-control-plane", 0.19, 1180, 610, 2048, 2090, 40, 210),
                    Sample("dev-worker", 0.09, 620, 480, 2048, 1480, 22, 30),
                    Sample("dev-worker2", 0.08, 590, 450, 2048, 1410, 20, 28),
                ]),
            Group(
                name: "mcp-catalog", subtitle: DashboardCopy.sharedVM(sessions: 3), icon: .container,
                target: .container("mcp-catalog"), samples: [Sample("mcp-catalog", 0.01, 140, 65, 1024, 560, 1, 0)]),
            Group(
                name: "buildx_buildkit_containerstack", subtitle: DashboardCopy.runningBuilder, icon: .package,
                target: .container("buildx_buildkit_containerstack"),
                samples: [Sample("buildx", 0, 47, 3880, 4096, 4200, 0, 0)]),
            Group(
                name: "Image builder", subtitle: DashboardCopy.runningBuilder, icon: .package,
                target: .appleBuilder, samples: [Sample("buildkit", 0.05, 54, 15, 1024, 321, 0, 0)]),
        ]
    }

    private func runningGroups() -> [ResourceDashboardRow] {
        members().map { group in
            let samples = hasRates ? group.samples : group.samples.sorted { $0.name < $1.name }
            let children = samples.map { sample -> ResourceDashboardRow in
                let target: ResourceDashboardTarget =
                    group.name == "dev"
                    ? .node(cluster: group.name, name: sample.name) : .container(sample.name)
                return row(sample, target: target)
            }
            let helpers = self == .unknownRoot ? [] : [group.helper].compactMap { $0 }
            if children.count == 1, var leaf = children.first {
                if case .container(let id) = group.target { leaf.id = "container:\(id)" }
                leaf.name = group.name
                leaf.subtitle = group.subtitle
                leaf.icon = group.icon
                leaf.target = group.target
                return leaf
            }
            return aggregate(group, children: children, helpers: helpers)
        }
    }

    private func aggregate(
        _ group: Group, children: [ResourceDashboardRow], helpers: [ResourceDashboardRow]
    ) -> ResourceDashboardRow {
        let missing = children.contains { $0.stats == .failed }
        let heldMissing = children.contains(where: \.heldUnreadable)
        let liveSamples = group.samples.filter { $0.name != "api" || self != .failed }
        let measurement = DashboardMemory.measure(group.samples.map { member($0, live: $0.name != "api" || !missing) })
        let configured = group.samples.map(\.size).reduce(0, +)
        let cpu = liveSamples.map(\.cpu).reduce(0, +)
        let node = group.name == "dev"
        return ResourceDashboardRow(
            id: "\(node ? "cluster" : "compose"):\(group.name)", name: group.name, subtitle: group.subtitle,
            icon: group.icon, target: group.target,
            children: children + helpers, expanded: group.expanded, stats: self == .first ? .measuring : .measured,
            cpu: hasRates ? cpu : nil,
            held: self == .unknownRoot
                ? nil
                : .init(
                    bytes: (children + helpers).compactMap { $0.held?.bytes }.reduce(0, +), partial: heldMissing),
            used: self == .first ? nil : measurement.usedBytes.map { .init(bytes: $0, partial: missing) },
            guestBar: self == .first ? nil : measurement.bar, size: .known(mb(configured)),
            network: hasRates && !node
                ? .init(bytes: liveSamples.map(\.net).reduce(0, +) * 1000, partial: missing) : nil,
            networkUnmeasured: node,
            io: hasRates ? .init(bytes: liveSamples.map(\.io).reduce(0, +) * 1000, partial: missing) : nil,
            partialCPU: missing)
    }

    private var hasRates: Bool { self != .first && self != .second }

    private func member(_ sample: Sample, live: Bool) -> DashboardMemory.Member {
        .init(
            usage: live ? mb(sample.used + sample.cache) : nil, fileCache: live ? mb(sample.cache) : nil,
            size: .known(mb(sample.size)))
    }

    private func row(_ sample: Sample, target: ResourceDashboardTarget) -> ResourceDashboardRow {
        let failed = self == .failed && sample.name == "api"
        let lost = self == .unreadableHeld && sample.name == "postgres"
        let live = self != .first && !failed
        let memory = member(sample, live: live)
        return ResourceDashboardRow(
            id: "container:\(sample.name)", name: sample.name, target: target,
            stats: failed ? .failed : (live ? .measured : .measuring), cpu: live && hasRates ? sample.cpu : nil,
            held: lost || self == .unknownRoot ? nil : .init(bytes: mb(sample.held)), heldUnreadable: lost,
            used: memory.measurement.usedBytes.map { .init(bytes: $0) }, guestBar: memory.measurement.bar,
            size: memory.size,
            network: live && hasRates && !sample.name.hasPrefix("dev-") ? .init(bytes: sample.net * 1000) : nil,
            networkUnmeasured: sample.name.hasPrefix("dev-"),
            io: live && hasRates ? .init(bytes: sample.io * 1000) : nil, nearLimit: memory.isNearLimit)
    }

    private static func helper(_ network: String, held: Int64, standalone: Bool = false) -> ResourceDashboardRow {
        ResourceDashboardRow(
            id: "helper:socktainer-dns-\(network)", name: standalone ? network : "DNS helper",
            subtitle: standalone ? "Network · DNS helper" : network, icon: standalone ? .network : nil,
            target: .network(network), stats: .helper, held: .init(bytes: mb(held)),
            stop: standalone ? .removeNetwork : .compose)
    }

    private static func idleHelpers(unavailable: Bool) -> [ResourceDashboardRow] {
        let shop = helper("cp-stub-e2e_default", held: 264)
        let app = helper("app_default", held: 259)
        var proxy = helper("proxy", held: 271, standalone: true)
        if unavailable {
            let id = String(repeating: "84be64d5", count: 8)
            proxy.id = "helper:socktainer-dns-\(id)"
            proxy.name = "DNS helper"
            proxy.subtitle = id
            proxy.target = .network(id)
            proxy.stop = .unavailable(networkID: id)
            proxy.held = nil
            proxy.heldUnreadable = true
        }
        return [
            ResourceDashboardRow(
                id: "compose:app", name: "app", subtitle: DashboardCopy.runningStack(containers: 1, running: 0),
                icon: .layers, target: .stack("app"),
                children: [app], stats: .helper, held: app.held),
            ResourceDashboardRow(
                id: "compose:cp-stub-e2e", name: "cp-stub-e2e",
                subtitle: DashboardCopy.runningStack(containers: 7, running: 0),
                icon: .layers, target: .stack("cp-stub-e2e"),
                children: [shop], stats: .helper, held: shop.held),
            proxy,
        ]
    }

    private static let otherVM = ResourceDashboardRow(
        id: "other", name: "Other VMs", subtitle: DashboardCopy.otherVMs(1), icon: .container,
        stats: .unmatched, held: .init(bytes: mb(690)), otherVMs: [.init(id: "old-test", held: mb(690))])

    private static func stopped(helpers: Bool) -> [ResourceDashboardRow] {
        return [
            .init(
                id: "compose:cp-stub-e2e", name: "cp-stub-e2e", subtitle: DashboardCopy.stoppedKind(.compose),
                icon: .layers,
                target: .stack("cp-stub-e2e"), stats: helpers ? .helper : .notRunning,
                held: helpers ? .init(bytes: mb(264)) : nil,
                contents: DashboardCopy.stoppedStack(count: 7, helperRuns: helpers),
                disk: gb(3.6)),
            .init(
                id: "compose:app", name: "app", subtitle: DashboardCopy.stoppedKind(.compose), icon: .layers,
                target: .stack("app"), stats: helpers ? .helper : .notRunning,
                held: helpers ? .init(bytes: mb(259)) : nil,
                contents: DashboardCopy.stoppedStack(count: 1, helperRuns: helpers),
                disk: gb(0.753)),
            .init(
                id: "container:letai-dev-postgres", name: "letai-dev-postgres",
                subtitle: DashboardCopy.stoppedKind(.standalone),
                icon: .container,
                target: .container("letai-dev-postgres"), stats: .notRunning, contents: "pgvector:0.8.1-pg18-trixie",
                disk: gb(0.743)),
            .init(
                id: "container:cpqueue-pg", name: "cpqueue-pg", subtitle: DashboardCopy.stoppedKind(.standalone),
                icon: .container,
                target: .container("cpqueue-pg"), stats: .notRunning, contents: "postgres:18-alpine", disk: gb(0.546)),
            .init(
                id: "container:buildx_buildkit_containerstack", name: "buildx_buildkit_containerstack",
                subtitle: DashboardCopy.stoppedKind(.buildx),
                icon: .package,
                target: .container("buildx_buildkit_containerstack"), stats: .notRunning,
                contents: DashboardCopy.count(1, of: "container"),
                disk: gb(0.482)),
            .init(
                id: "container:shared-off", name: "shared-off", subtitle: "Container", icon: .container,
                target: .container("shared-off"), stats: .notRunning, contents: "alpine:3.20", disk: gb(0.44)),
            .init(
                id: "container:buildkit", name: "Image builder", subtitle: "Builder", icon: .package,
                target: .appleBuilder, stats: .notRunning, contents: "1 container"),
            .init(
                id: "cluster:demo", name: "demo", subtitle: DashboardCopy.stoppedKind(.cluster), icon: .network,
                target: .cluster("demo"), stats: .notRunning, networkUnmeasured: true,
                contents: DashboardCopy.clusterContents(nodes: 1, version: "v1.35.5")),
        ]
    }

    private static func disk(busy: Bool, stale: Bool = false, idle: Bool = false) -> ResourceDashboardDisk {
        let showsBudget = busy || idle
        let kinds: [ResourceDashboardDisk.Item] = [
            .init(
                name: "Builder", bytes: gb(busy ? 16 : 15.99), note: showsBudget ? nil : "Stopped",
                target: .diskKind(.builders)),
            .init(
                name: "Images", bytes: gb(14.5),
                note: showsBudget ? nil : (stale ? "Unused unknown" : "8 of 17 unused"),
                target: .diskKind(.images)),
            .init(
                name: "Containers", bytes: gb(busy ? 6.4 : 5.65),
                note: showsBudget ? nil : (stale ? "Stopped unknown" : "5.7 GB stopped"), target: .diskKind(.containers)
            ),
            .init(
                name: "Volumes", bytes: gb(busy ? 4.3 : 3.51),
                note: showsBudget
                    ? nil : (stale ? "Unused unknown" : "\(ResourceDashboardFormat.compactDisk(gb(1))) unused"),
                target: .diskKind(.volumes)),
        ]
        let unused: [ResourceDashboardDisk.Item] = [
            .init(name: "Stopped containers", bytes: gb(idle ? 5.65 : 2.6), target: .unused(.containers)),
            .init(name: "Unused volumes", bytes: gb(1), target: .unused(.volumes)),
        ]
        let volumes =
            busy
            ? [volume("analytics_events", 2.1), volume("shop_pgdata", 1.4)]
            : [volume("84be64d5-b333…", 1.75)]
        let containers =
            busy
            ? [item("clickhouse", 0.91), item("postgres", 0.75)]
            : [
                item("app-db-1", 0.753), item("letai-dev-postgres", 0.743),
                item("cp-stub-e2e-api-postgres-1", 0.737), item("cp-stub-e2e-autumn-redis-1", 0.708),
            ]
        return ResourceDashboardDisk(
            measured: DashboardCopy.diskMeasurement(time: "14:32", status: stale ? DashboardCopy.stale : nil),
            total: kinds.compactMap(\.bytes).reduce(0, +), capacity: gb(994), free: gb(busy ? 112 : 31),
            kinds: kinds, breakdown: showsBudget ? unused : kinds,
            largest: [volume("Builder cache", 15.51)] + volumes + containers,
            showSummary: !showsBudget, canReclaim: !busy && !stale)
    }

    private static func volume(_ name: String, _ size: Double) -> ResourceDashboardDisk.Item {
        .init(name: name, bytes: gb(size), target: .volume(name))
    }

    private static func item(_ name: String, _ size: Double) -> ResourceDashboardDisk.Item {
        .init(name: name, bytes: gb(size), target: .container(name))
    }
}

private func mb(_ value: Int64) -> Int64 { value * 1024 * 1024 }
private func gb(_ value: Double) -> Int64 { Int64((value * 1_000_000_000).rounded()) }
