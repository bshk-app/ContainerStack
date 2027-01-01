import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

struct WelcomeStackControlsTests {
    @Test func missingStatusDoesNotClaimZeroServicesAndReplicasCountOnce() {
        #expect(WelcomeStackServices(nil).summary == "Not inspected")
        #expect(WelcomeStackServices([]).summary == "Not inspected")
        let services = WelcomeStackServices([
            status("web", running: false), status("db", running: false), status("web", running: true),
        ])
        #expect(services.services.map(\.id) == ["web", "db"])
        #expect(services.services.first?.isRunning == true)
        #expect(services.summary == "2 services, 1 running")
    }

    @Test func displayedStackDoesNotFollowTheListAfterDown() {
        let first = ComposeStack(name: "first", fileURL: URL(fileURLWithPath: "/fixture/first.yml"))
        let second = ComposeStack(name: "second", fileURL: URL(fileURLWithPath: "/fixture/second.yml"))
        var selection = WelcomeStackSelection()
        selection.capture(first)
        #expect(selection.displayed(in: [first, second])?.id == first.id)
        selection.capture(second)
        #expect(selection.displayed(in: [second])?.id == first.id)
        #expect(selection.active(in: [second]) == nil)
        #expect(selection.active(in: [second, first])?.id == first.id)
    }

    private func status(_ name: String, running: Bool) -> ComposeServiceStatus {
        .init(name: name, state: running ? "running" : "exited", health: nil, publishedPorts: [], isRunning: running)
    }
}
