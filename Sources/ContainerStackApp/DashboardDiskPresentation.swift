import ContainerStackCore
import Foundation

extension DashboardMetricsModel {
    func diskPresentation(
        _ accounting: DashboardDiskAccounting?, runtime: RuntimeState, layout: ResourceDashboardState.Layout
    ) -> ResourceDashboardDisk {
        let busy = if case .busy = layout { true } else { false }
        let status: String? =
            switch disk.phase {
            case .idle: disk.stale ? "Stale" : nil
            case .updating: "Updating"
            case .retryAt(let deadline):
                "Retry in \(max(1, (deadline - diskClockOrigin.duration(to: sources.now())).components.seconds + 1)) s"
            }
        let time = disk.snapshot?.measuredAt.formatted(date: .omitted, time: .shortened)
        let measured = [time.map { "Measured at \($0)" } ?? "Disk sizes unavailable", status]
            .compactMap { $0 }.joined(separator: " · ")
        var result = ResourceDashboardDisk(
            measured: measured, total: accounting?.reportedBytes,
            capacity: capacity?.total, free: capacity?.available, showSummary: !busy,
            canReclaim: runtime.allowsMutations, coverage: coverage(accounting))
        guard let accounting else { return result }
        result.hasCompleteTotal = accounting.total != nil
        result.kinds = kindItems(accounting)
        result.breakdown = busy ? unusedItems(accounting) : result.kinds
        result.largest = accounting.largest.map { item in
            let target: ResourceDashboardTarget =
                switch item.kind {
                case .container, .builder: .container(item.key)
                case .volume, .builderState: .volume(item.key)
                }
            return .init(name: item.name, bytes: item.bytes, note: nil, target: target, stableID: item.id)
        }
        return result
    }

    private func kindItems(_ accounting: DashboardDiskAccounting) -> [ResourceDashboardDisk.Item] {
        let unused = inventory.references(builders: builders, host: host).unusedImages(inventory.images)
        let images = unused.map { "\($0.unused) of \($0.total) unused" } ?? "Unused unknown"
        let stopped = accounting.stoppedContainers.bytes.map { "\(ResourceDashboardFormat.compactDisk($0)) stopped" }
        let volumes = accounting.unusedVolumes.bytes.map { "\(ResourceDashboardFormat.compactDisk($0)) unused" }
        return [
            item(
                "Builder", accounting.builders, note: accounting.buildersStopped == true ? "Stopped" : nil,
                target: .diskKind(.builders)),
            item("Images", accounting.images, note: images, target: .diskKind(.images)),
            item(
                "Containers", accounting.containers, note: stopped ?? "Stopped unknown", target: .diskKind(.containers)),
            item("Volumes", accounting.volumes, note: volumes ?? "Unused unknown", target: .diskKind(.volumes)),
        ]
    }

    private func unusedItems(_ accounting: DashboardDiskAccounting) -> [ResourceDashboardDisk.Item] {
        [
            item("Stopped containers", accounting.stoppedContainers, target: .unused(.containers)),
            item("Unused volumes", accounting.unusedVolumes, target: .unused(.volumes)),
        ]
    }

    private func item(
        _ name: String, _ amount: DashboardDiskSubtotal, note: String? = nil, target: ResourceDashboardTarget
    ) -> ResourceDashboardDisk.Item {
        .init(
            name: name, bytes: amount.bytes,
            note: amount.complete
                ? note
                : [note, amount.bytes == nil ? nil : "Incomplete"].compactMap { $0 }
                    .joined(separator: " · "),
            target: target)
    }

    private func coverage(_ accounting: DashboardDiskAccounting?) -> String {
        guard let accounting else { return "" }
        let kinds: [(DashboardDiskAccounting.Exclusion, String)] = [
            (.cluster, "Cluster"), (.appleBuilder, "image builder"), (.dnsHelper, "DNS helper"),
        ]
        let known = kinds.compactMap { accounting.exclusions.contains($0.0) ? $0.1 : nil }
        var descriptions: [String] = []
        if accounting.total == nil { descriptions.append("Reported sizes are incomplete") }
        if !accounting.exclusionCoverageKnown { descriptions.append("Disk coverage unknown") }
        if !known.isEmpty {
            let names = ListFormatter.localizedString(byJoining: known)
            descriptions.append("\(names.capitalized.prefix(1))\(names.dropFirst()) disks are not counted")
        }
        return descriptions.joined(separator: " · ")
    }
}
