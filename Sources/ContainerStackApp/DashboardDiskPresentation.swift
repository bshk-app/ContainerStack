import ContainerStackCore
import Foundation

extension DashboardMetricsModel {
    func diskPresentation(
        _ accounting: DashboardDiskAccounting?, unusedImages: DashboardReferenceInventory.ImageCount?,
        runtime: RuntimeState, layout: ResourceDashboardState.Layout
    ) -> ResourceDashboardDisk {
        let showsBudget: Bool
        switch layout {
        case .busy, .idle: showsBudget = true
        case .helpers, .offline: showsBudget = false
        }
        let idle: Bool
        if case .idle = layout { idle = true } else { idle = false }
        let canReclaim: Bool
        switch layout {
        case .idle, .helpers: canReclaim = runtime.allowsMutations
        case .busy, .offline: canReclaim = false
        }
        let status: String? =
            switch disk.phase {
            case .idle: disk.stale ? DashboardCopy.stale : nil
            case .updating: DashboardCopy.updating
            case .retryAt(let deadline):
                "Retry in \(max(1, (deadline - diskClockOrigin.duration(to: sources.now())).components.seconds + 1)) s"
            }
        let time = disk.snapshot?.measuredAt.formatted(date: .omitted, time: .shortened)
        let measured = DashboardCopy.diskMeasurement(time: time, status: status)
        var result = ResourceDashboardDisk(
            measured: measured, total: accounting?.reportedBytes,
            capacity: capacity?.total, free: capacity?.available, showSummary: !showsBudget,
            canReclaim: canReclaim, coverage: coverage(accounting))
        guard let accounting else { return result }
        result.hasCompleteTotal = accounting.total != nil
        let kinds = kindItems(accounting, unusedImages: unusedImages)
        result.kinds =
            showsBudget
            ? kinds.map { item in
                var budget = item
                if !idle || item.target != .diskKind(.images) { budget.note = nil }
                return budget
            } : kinds
        result.breakdown = showsBudget ? unusedItems(accounting) : kinds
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

    private func kindItems(
        _ accounting: DashboardDiskAccounting, unusedImages: DashboardReferenceInventory.ImageCount?
    ) -> [ResourceDashboardDisk.Item] {
        let images = unusedImages.map { "\($0.unused) of \($0.total) unused" } ?? "Unused unknown"
        let stopped = subtotalNote(accounting.stoppedContainers, label: "stopped")
        let volumes = subtotalNote(accounting.unusedVolumes, label: "unused")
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

    private func subtotalNote(_ subtotal: DashboardDiskSubtotal, label: String) -> String? {
        subtotal.bytes.map { "\(subtotal.complete ? "" : "≥ ")\(ResourceDashboardFormat.compactDisk($0)) \(label)" }
    }

    private func unusedItems(_ accounting: DashboardDiskAccounting) -> [ResourceDashboardDisk.Item] {
        [
            item(
                "Stopped containers", accounting.stoppedContainers,
                note: accounting.stoppedContainers.bytes == nil ? "Stopped unknown" : nil, target: .unused(.containers)),
            item(
                "Unused volumes", accounting.unusedVolumes,
                note: accounting.unusedVolumes.bytes == nil ? "Unused unknown" : nil, target: .unused(.volumes)),
        ]
    }

    private func item(
        _ name: String, _ amount: DashboardDiskSubtotal, note: String? = nil, target: ResourceDashboardTarget
    ) -> ResourceDashboardDisk.Item {
        let annotations = [note, amount.bytes != nil && !amount.complete ? "Incomplete" : nil].compactMap { $0 }
        return .init(
            name: name, bytes: amount.bytes, note: annotations.isEmpty ? nil : annotations.joined(separator: " · "),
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
        return descriptions.joined(separator: "\n")
    }
}
