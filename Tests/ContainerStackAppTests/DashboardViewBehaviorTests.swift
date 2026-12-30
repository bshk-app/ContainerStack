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
}
