import ContainerStackCore
import Foundation

@MainActor
extension RuntimeViewModel {
    enum DashboardList: CaseIterable, Hashable {
        case containers, networks, images, volumes

        var diskList: DashboardDiskCoordinator.List? {
            switch self {
            case .containers: .containers
            case .networks: nil
            case .images: .images
            case .volumes: .volumes
            }
        }
    }

    var isResourceDashboardVisible: Bool { dashboardMetrics.isResourceDashboardVisible }

    var dashboardInventory: DashboardMetricsInventory {
        let cluster = clusters.dashboardInventoryEpoch == inventoryEpoch ? clusters.dashboardClusterInventory : nil
        return DashboardMetricsInventory(
            containers: inventoryForDashboard(.containers, containers),
            networks: inventoryForDashboard(.networks, networks),
            images: inventoryForDashboard(.images, images),
            volumes: inventoryForDashboard(.volumes, volumes),
            clusters: cluster?.clusters, nodes: cluster?.nodes,
            failedLists: Set(
                dashboardListFailures.compactMap { list, failure in
                    failure.epoch == inventoryEpoch ? list : nil
                }))
    }

    @discardableResult
    func bindClusterDashboard(_ section: ClusterSectionModel) -> ClusterSectionModel {
        section.observeDashboardInventory(
            epoch: { [weak self] in self?.inventoryEpoch },
            didChange: { [weak self, weak section] in
                guard let self, clusters === section else { return }
                dashboardMetrics.setInventory(dashboardInventory)
            })
        return section
    }

    private func inventoryForDashboard<Value>(_ list: DashboardList, _ value: Value) -> Value? {
        dashboardInventoryEpochs[list] == inventoryEpoch ? value : nil
    }

    func setResourceDashboardVisible(_ visible: Bool) {
        guard visible != isResourceDashboardVisible else { return }
        if visible {
            syncDashboardRuntime()
            dashboardMetrics.setInventory(dashboardInventory)
        }
        let reader = dashboardRootReader
        dashboardMetrics.setVisible(
            visible, probe: { [weak self] in _ = await self?.systemStatusOutput() },
            latestStatus: { await reader.latest })
    }

    func syncDashboardRuntime() {
        if runtimeState.isHealthy { dashboardHealthyEpoch = inventoryEpoch }
        dashboardMetrics.setRuntime(
            .init(
                state: runtimeState, epoch: inventoryEpoch, generation: lifecycle.generation,
                executable: runtimeConfiguration().containerPath))
        if isResourceDashboardVisible { dashboardMetrics.setInventory(dashboardInventory) }
    }

    func beginListRequest() -> Int {
        listRequestSequence &+= 1
        return listRequestSequence
    }

    func acceptListSuccess(_ list: DashboardList, epoch: Int, started: Int) -> Bool {
        guard inventoryEpochIsCurrent(epoch), started > publishedListStarts[list, default: 0] else { return false }
        publishedListStarts[list] = started
        return true
    }

    func acceptListFailure(_ list: DashboardList, epoch: Int, started: Int) -> Bool {
        guard inventoryEpochIsCurrent(epoch), started > publishedListStarts[list, default: 0] else { return false }
        let previous = dashboardListFailures[list]
        return previous?.epoch != epoch || started >= (previous?.started ?? 0)
    }

    func dashboardListCompleted(
        _ list: DashboardList, epoch: Int, ids: Set<String>?, started: Int? = nil, failureMessage: String? = nil
    ) {
        guard inventoryEpochIsCurrent(epoch) else { return }
        let started = started ?? listRequestSequence
        if ids == nil {
            dashboardListFailures[list] = (epoch, started, failureMessage)
        } else {
            dashboardInventoryEpochs[list] = epoch
            if dashboardListFailures[list].map({ $0.epoch != epoch || $0.started <= started }) == true {
                dashboardListFailures.removeValue(forKey: list)
            }
        }
        let metrics = dashboardMetrics
        if let diskList = list.diskList {
            metrics.disk.publish(diskList, ids: ids, epoch: epoch)
        }
        metrics.setInventory(dashboardInventory)
    }

    var dashboardInventoryWarning: String? {
        let clusterError = clusters.dashboardInventoryEpoch == inventoryEpoch ? clusters.inventoryError : nil
        var messages = [clusterError].compactMap { $0 }
        if runtimeState.isHealthy {
            for list in DashboardList.allCases {
                guard let failure = dashboardListFailures[list], failure.epoch == inventoryEpoch,
                    let message = failure.message
                else { continue }
                messages.append(message)
            }
        }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    func refreshFromRuntimeControls() async {
        if isResourceDashboardVisible { dashboardMetrics.refresh() }
        await refresh()
    }
}
