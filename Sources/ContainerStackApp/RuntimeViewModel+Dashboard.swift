import ContainerStackCore
import Foundation

@MainActor
extension RuntimeViewModel {
    enum DashboardList: Hashable {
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
        let cluster = clusters.dashboardClusterInventory
        return DashboardMetricsInventory(
            containers: inventoryForDashboard(.containers, containers),
            networks: inventoryForDashboard(.networks, networks),
            images: inventoryForDashboard(.images, images),
            volumes: inventoryForDashboard(.volumes, volumes),
            clusters: cluster?.clusters, nodes: cluster?.nodes)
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

    func dashboardListCompleted(_ list: DashboardList, epoch: Int, ids: Set<String>?) {
        guard inventoryEpochIsCurrent(epoch) else { return }
        dashboardInventoryEpochs[list] = ids == nil ? nil : epoch
        let metrics = dashboardMetrics
        if let diskList = list.diskList {
            metrics.disk.publish(diskList, ids: ids, epoch: epoch)
        }
        if metrics.isResourceDashboardVisible { metrics.setInventory(dashboardInventory) }
    }

    func refreshFromRuntimeControls() async {
        if isResourceDashboardVisible { dashboardMetrics.refresh() }
        await refresh()
    }
}
