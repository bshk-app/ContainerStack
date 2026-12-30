import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardViewBehaviorTests {
    @Test func searchDisclosureCanCollapseAndExpandIndependently() {
        var disclosure = DashboardDisclosure()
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
}
