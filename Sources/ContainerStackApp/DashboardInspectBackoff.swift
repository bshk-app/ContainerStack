import Foundation

struct DashboardInspectBackoff {
    private var delay = 5
    private(set) var retryAt: ContinuousClock.Instant?

    mutating func recordFailure(started: ContinuousClock.Instant) {
        delay = min(delay * 2, 60)
        retryAt = started + .seconds(delay)
    }

    func isDue(at now: ContinuousClock.Instant) -> Bool {
        retryAt.map { now >= $0 } ?? true
    }
}
