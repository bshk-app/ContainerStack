import Darwin
import Foundation

enum ClusterFileLock {
    static func openLock(home: URL, name: String) throws -> Int32 {
        let directory = home.appending(path: ".containerstack")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: name).path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return descriptor
    }

    static func release(_ descriptor: Int32) {
        // A child can still hold a duplicate between fork and exec. Closing our copy alone leaves the lock held.
        while flock(descriptor, LOCK_UN) != 0 && errno == EINTR {}
        close(descriptor)
    }

    static func run<T: Sendable>(
        home: URL, name: String, deadline: ContinuousClock.Instant,
        timeout: ProcessRunnerError, operation: @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let descriptor = try openLock(home: home, name: name)
        defer { release(descriptor) }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            guard ContinuousClock.now < deadline else { throw timeout }
            try await Task.sleep(until: min(deadline, .now + .milliseconds(50)), clock: .continuous)
        }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw timeout }
        return try await operation()
    }
}

extension ClusterCommands {
    func withMutationLock<T: Sendable>(
        budget: ClusterCommandBudget? = nil, duringRestart: Bool = false,
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        try validateKubeconfigPaths()
        let lease = duringRestart ? nil : try ClusterRestartLease(home: home, mutation: true)
        defer { withExtendedLifetime(lease) {} }
        let wait = min(.seconds(30), budget.map { $0.now().duration(to: $0.latestStart) } ?? .seconds(30))
        let deadline = ContinuousClock.now + wait
        let timeout =
            budget?.timeoutError(containerPath)
            ?? ProcessRunnerError.timedOut(executablePath: "Waiting for another cluster operation", seconds: 30)
        return try await lock.run(before: deadline, timeout: timeout) {
            try await ClusterFileLock.run(
                home: home, name: "cluster-operation.lock", deadline: deadline, timeout: timeout,
                operation: operation)
        }
    }
}

public final class ClusterRestartLease: Sendable {
    private let descriptor: Int32

    public convenience init(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        try self.init(home: home, mutation: false)
    }

    fileprivate init(home: URL, mutation: Bool) throws {
        let file = try ClusterFileLock.openLock(home: home, name: "cluster-restart.lock")
        let mode = mutation ? LOCK_SH : LOCK_EX
        guard flock(file, mode | LOCK_NB) == 0 else {
            let code = errno
            close(file)
            if code == EWOULDBLOCK { throw RestartInProgress() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        descriptor = file
    }

    deinit { ClusterFileLock.release(descriptor) }

    private struct RestartInProgress: Error, CustomStringConvertible {
        let description = "A runtime restart or cluster operation is in progress. Try again when it finishes."
    }
}
