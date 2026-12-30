import Foundation
import Testing

@testable import ContainerStackApp

struct DashboardInspectBackoffTests {
    @Test func inspectTransportFailuresUseIndependentCappedDeadlines() {
        let start = ContinuousClock.now
        var now = start
        var backoff = DashboardInspectBackoff()
        #expect(backoff.isDue(at: now))
        for seconds in [10, 20, 40, 60, 60] {
            backoff.recordFailure(started: now)
            #expect(backoff.retryAt == now + .seconds(seconds))
            #expect(!backoff.isDue(at: now + .seconds(seconds - 1)))
            now += .seconds(seconds)
            #expect(backoff.isDue(at: now))
        }
    }
}
