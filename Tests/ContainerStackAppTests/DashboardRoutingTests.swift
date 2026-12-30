import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardRoutingTests {
    @Test func dashboardIsDefaultAndCannotBeHidden() {
        #expect(DashboardNavigation().selection == .overview)
        #expect(DashboardDestination.overview.rawValue == "overview")
        #expect(DashboardDestination.overview.title == "Dashboard")
        let hidden = DashboardDestination.hiddenItems(from: "overview,images")
        #expect(hidden == [.images])
        #expect(DashboardDestination.storedValue(hiding: [.overview, .images]) == "images")
    }

    @Test func resourceLinksSelectTheExactItemAndResetThePriorView() {
        let stackID = UUID()
        let inventory = DashboardRouting.Inventory(
            containerIDs: ["worker"], stackIDs: ["project": stackID],
            clusterNodes: ["dev": ["dev-worker"]], networkIDs: ["network-full-id"],
            volumeNames: ["volume-state"])
        let cases: [(ResourceDashboardTarget, DashboardDestination, DashboardRouting.Selection)] = [
            (.container("worker"), .containers, .container("worker")),
            (.stack("project"), .stacks, .stack(stackID)),
            (.cluster("dev"), .kubernetes, .cluster("dev", node: nil)),
            (.node(cluster: "dev", name: "dev-worker"), .kubernetes, .cluster("dev", node: "dev-worker")),
            (.network("network-full-id"), .networks, .network("network-full-id")),
            (.volume("volume-state"), .volumes, .volume("volume-state")),
        ]
        for (target, destination, selection) in cases {
            let route = DashboardRouting.resolve(target, inventory: inventory)
            var navigation = DashboardNavigation(selection: .stacks, searchText: "old", openedStackID: UUID())
            var resources = ResourceSelection(imageID: "previous", isInspectorShown: false)
            let container = route.apply(navigation: &navigation, resources: &resources)

            #expect(route.selection == selection)
            #expect(!route.unavailable)
            #expect(navigation.selection == destination)
            #expect(navigation.searchText.isEmpty)
            #expect(navigation.openedStackID == nil)
            #expect(resources.isInspectorShown)
            #expect(resources.imageID == nil)
            if case .container(let id) = selection { #expect(container == id) }
        }
    }

    @Test func categoryAndMissingItemRoutes() {
        let inventory = DashboardRouting.Inventory()
        let builder = DashboardRouting.resolve(.appleBuilder, inventory: inventory)
        #expect(builder.destination == nil)
        for (kind, destination) in [
            (ResourceDashboardTarget.DiskKind.builders, DashboardDestination.containers),
            (.images, .images), (.containers, .containers), (.volumes, .volumes),
        ] {
            for target in [ResourceDashboardTarget.diskKind(kind), .unused(kind)] {
                let route = DashboardRouting.resolve(target, inventory: inventory)
                #expect(route.destination == destination)
                #expect(route.selection == .none)
                #expect(!route.unavailable)
            }
        }

        let missing = DashboardRouting.resolve(.network("removed-network-id"), inventory: inventory)
        #expect(missing.destination == .networks)
        #expect(missing.selection == .none)
        #expect(missing.unavailable)
    }
}
