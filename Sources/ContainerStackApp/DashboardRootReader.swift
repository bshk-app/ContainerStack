import ContainerStackCore
import Foundation

struct DashboardStatusRead: Equatable, Sendable {
    let output: String
    let startedAt: ContinuousClock.Instant
    let executable: String
    let generation: Int
}

actor DashboardRootReader {
    struct Observation: Sendable {
        let read: DashboardStatusRead
        let root: String?
    }

    private(set) var latest: Observation?

    func accept(_ read: DashboardStatusRead) {
        if let latest, read.startedAt < latest.read.startedAt { return }
        let root = RuntimeStatusParser.isRunning(read.output) ? RuntimeStatusParser.appRoot(read.output) : nil
        latest = Observation(read: read, root: root.flatMap { $0.hasPrefix("/") ? $0 : nil })
    }
}
