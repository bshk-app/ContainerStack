import ContainerStackCore
import Foundation

struct DashboardRouting {
    struct Inventory {
        var containerIDs: Set<String> = []
        var stackIDs: [String: UUID] = [:]
        var clusterNodes: [String: Set<String>] = [:]
        var networkIDs: Set<String> = []
        var volumeNames: Set<String> = []
    }

    static func stackIDs(_ stacks: [ComposeStack]) -> [String: UUID] {
        Dictionary(stacks.reversed().map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    enum Selection: Equatable {
        case none
        case container(String)
        case stack(UUID)
        case cluster(String, node: String?)
        case network(String)
        case volume(String)
    }

    let destination: DashboardDestination?
    let selection: Selection
    var unavailable: Bool = false

    var settingsPane: SettingsPane? { destination == nil ? .imageBuilder : nil }

    func revealingDestination(in storedItems: String) -> String {
        guard let destination else { return storedItems }
        let hidden = DashboardDestination.hiddenItems(from: storedItems).subtracting([destination])
        return DashboardDestination.storedValue(hiding: hidden)
    }

    static func resolve(_ target: ResourceDashboardTarget, inventory: Inventory) -> Self {
        switch target {
        case .container(let id):
            return item(.containers, inventory.containerIDs.contains(id) ? .container(id) : nil)
        case .stack(let project):
            return item(.stacks, inventory.stackIDs[project].map(Selection.stack))
        case .cluster(let name):
            return item(.kubernetes, inventory.clusterNodes[name] == nil ? nil : .cluster(name, node: nil))
        case .node(let cluster, let name):
            let found = inventory.clusterNodes[cluster]?.contains(name) == true
            return item(.kubernetes, found ? .cluster(cluster, node: name) : nil)
        case .network(let id):
            return item(.networks, inventory.networkIDs.contains(id) ? .network(id) : nil)
        case .volume(let name):
            return item(.volumes, inventory.volumeNames.contains(name) ? .volume(name) : nil)
        case .appleBuilder:
            return Self(destination: nil, selection: .none)
        case .diskKind(let kind), .unused(let kind):
            let destination: DashboardDestination =
                switch kind {
                case .builders, .containers: .containers
                case .images: .images
                case .volumes: .volumes
                }
            return Self(destination: destination, selection: .none)
        }
    }

    private static func item(_ destination: DashboardDestination, _ selection: Selection?) -> Self {
        .init(destination: destination, selection: selection ?? .none, unavailable: selection == nil)
    }

    func apply(navigation: inout DashboardNavigation, resources: inout ResourceSelection) -> String? {
        navigation.openedStackID = nil
        navigation.searchText = ""
        guard let destination else { return nil }
        navigation.open(destination)
        resources = ResourceSelection()
        switch selection {
        case .none: break
        case .container(let id): return id
        case .stack(let id): resources.stackID = id
        case .cluster(let name, let node):
            resources.clusterName = name
            resources.clusterNodeName = node
        case .network(let id): resources.networkID = id
        case .volume(let name): resources.volumeName = name
        }
        return nil
    }
}
