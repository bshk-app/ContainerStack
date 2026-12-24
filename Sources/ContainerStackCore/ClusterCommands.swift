import Darwin
import Foundation
import Synchronization

public enum ClusterCommandError: Error, Equatable, Sendable, CustomStringConvertible {
    case kubeconfigAlias
    case kubeconfigNotCreated(path: String, errno: Int32)
    case failed(command: String, status: Int32, message: String)

    public var description: String {
        switch self {
        case .kubeconfigAlias:
            "~/.containerstack/kubeconfig is the same file as ~/.kube/config; remove the link"
        case .kubeconfigNotCreated(let path, let code):
            "cannot create \(path): \(String(cString: strerror(code)))"
        case .failed(let command, let status, let message):
            "container \(command) exited with status \(status)" + (message.isEmpty ? "" : ": \(message)")
        }
    }
}

public struct ClusterCommands: Sendable {
    public struct Launch: Equatable, Sendable {
        public let executablePath: String
        public let arguments: [String]
        public let environment: [String: String]
        public let output: ProcessRunner.OutputMode
        public let timeout: Duration
        let deadline: ProcessRunner.Deadline?
    }

    public typealias Spawn = @Sendable (Launch) throws -> ProcessRunner.Result

    public enum Kubeconfig: Sendable {
        case managed, userDefault
    }

    public let containerPath: String
    public let home: URL
    private let environment: [String: String]
    private let spawn: Spawn
    let capabilityCache: ClusterCapabilityCache
    private let mutationOutput: ProcessRunner.OutputMode
    let lock: ClusterOperationLock
    private static let successfulStarts = Mutex([ClusterIdentity: Date]())

    public init(
        containerPath: String, home: URL, environment: [String: String],
        mutationOutput: ProcessRunner.OutputMode = .inherit
    ) {
        self.init(
            containerPath: containerPath, home: home, environment: environment,
            mutationOutput: mutationOutput, spawn: Self.processRunnerSpawn)
    }

    init(
        containerPath: String,
        home: URL,
        environment: [String: String],
        mutationOutput: ProcessRunner.OutputMode = .inherit,
        spawn: @escaping Spawn,
        capabilityCache: ClusterCapabilityCache = .shared,
        lock: ClusterOperationLock = .shared
    ) {
        self.containerPath = containerPath
        self.home = home
        self.environment = environment
        self.mutationOutput = mutationOutput
        self.spawn = spawn
        self.capabilityCache = capabilityCache
        self.lock = lock
    }

    public var managedKubeconfig: URL {
        home.appending(path: ".containerstack/kubeconfig")
    }

    public var userKubeconfig: URL {
        home.appending(path: ".kube/config")
    }

    var userStops: ClusterUserStops { ClusterUserStops(home: home) }

    public func list() async throws -> String {
        try await list(budget: nil)
    }

    func list(budget: ClusterCommandBudget?) async throws -> String {
        try await run(
            ["list", "--format", "json"], timeout: .seconds(20), output: .captureSeparately,
            changesState: false, budget: budget)
    }

    public func create(name: String, options: [String]) async throws {
        try await run(["create", "--name", name] + options, timeout: .seconds(15 * 60))
    }

    public func start(name: String) async throws {
        try await run(["start", "--name", name], timeout: .seconds(10 * 60))
    }

    public func stop(name: String) async throws {
        try await withMutationLock {
            var cluster = await listedCluster(named: name)
            try Task.checkCancellation()
            try await stopCluster(name: name)
            if cluster == nil, let stopped = await listedCluster(named: name), stopped.state == .stopped {
                cluster = stopped
            }
            if let cluster { userStops.record(cluster) }
        }
    }

    public func stopForRestart(name: String) async throws {
        try await withMutationLock {
            userStops.clear(name)
            try await stopCluster(name: name)
        }
    }

    private func listedCluster(named name: String) async -> KubernetesCluster? {
        guard let listing = try? await list(),
            let clusters = try? KubernetesCluster.decodeList(Data(listing.utf8))
        else { return nil }
        return clusters.first { $0.name == name }
    }

    private func stopCluster(name: String) async throws {
        let result = try await launch(
            ["cluster", "stop", "--name", name], timeout: .seconds(2 * 60), output: mutationOutput)
        _ = try checkedOutput(result, subcommand: "stop")
        clearStartEvidence(for: name)
    }

    func stop(name: String, budget: ClusterCommandBudget, expected: KubernetesCluster?) async throws {
        let timeout = budget.timeoutError(containerPath)
        try await withMutationLock(budget: budget, duringRestart: true) {
            if let expected {
                let listing = try await list(budget: budget)
                let clusters = try KubernetesCluster.decodeList(Data(listing.utf8))
                guard let current = clusters.first(where: { $0.name == name }),
                    current.creationDate == expected.creationDate, current.nodes == expected.nodes,
                    !current.remove, current.state == .running
                else { throw ClusterListError.invalid("cluster changed before stop") }
            }
            let result = try await invoke(timeout: .seconds(120), output: .captureSeparately, budget: budget) {
                remaining in
                let grace = min(30, remaining.components.seconds / 3)
                guard grace >= 1 else { throw timeout }
                return ["cluster", "stop", "--name", name, "--time", String(grace)]
            }
            _ = try checkedOutput(result, subcommand: "stop")
            clearStartEvidence(for: name)
        }
    }

    public func delete(name: String) async throws {
        try await run(["delete", "--name", name], timeout: .seconds(5 * 60))
    }

    public func writeConfig(
        name: String, into target: Kubeconfig = .managed, prepare: @Sendable () throws -> Void = {}
    ) async throws {
        try await withMutationLock {
            try prepare()
            let result = try await launch(
                ["cluster", "write-config", "--name", name], timeout: .seconds(30),
                output: mutationOutput, kubeconfig: target)
            _ = try checkedOutput(result, subcommand: "write-config")
        }
    }

    @discardableResult
    private func run(
        _ arguments: [String],
        timeout: Duration,
        output: ProcessRunner.OutputMode? = nil,
        kubeconfig: Kubeconfig = .managed,
        changesState: Bool = true,
        budget: ClusterCommandBudget? = nil
    ) async throws -> String {
        let execute = { @Sendable in
            let result = try await launch(
                ["cluster"] + arguments, timeout: timeout, output: output ?? mutationOutput, kubeconfig: kubeconfig,
                budget: budget)
            let text = try checkedOutput(result, subcommand: arguments[0])
            if changesState, arguments.count >= 3, arguments[1] == "--name" {
                recordClusterAction(arguments[0], name: arguments[2])
            }
            return text
        }
        return try await changesState ? withMutationLock(execute) : execute()
    }

    private struct ClusterIdentity: Hashable {
        let containerPath: String
        let home: URL
        let name: String
    }

    func sawSuccessfulStart(of cluster: KubernetesCluster) -> Bool {
        let key = ClusterIdentity(containerPath: containerPath, home: home, name: cluster.name)
        return Self.successfulStarts.withLock {
            guard let date = $0[key] else { return false }
            return date >= cluster.creationDate
        }
    }

    func recordClusterAction(_ action: String, name: String) {
        let key = ClusterIdentity(containerPath: containerPath, home: home, name: name)
        switch action {
        case "create", "start":
            Self.successfulStarts.withLock { $0[key] = Date() }
            userStops.clear(name)
        case "delete":
            Self.successfulStarts.withLock { $0[key] = nil }
            userStops.clear(name)
        default: break
        }
    }

    func clearStartEvidence(for name: String) {
        let key = ClusterIdentity(containerPath: containerPath, home: home, name: name)
        Self.successfulStarts.withLock { $0[key] = nil }
    }

    static func clearRuntimeStartEvidence(containerPath: String) {
        successfulStarts.withLock { records in
            records = records.filter { $0.key.containerPath != containerPath }
        }
    }

    func checkedOutput(_ result: ProcessRunner.Result, subcommand: String) throws -> String {
        guard result.status == 0 else {
            throw ClusterCommandError.failed(
                command: "cluster \(subcommand)", status: result.status,
                message: result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.output
    }

    func launch(
        _ arguments: [String],
        timeout: Duration,
        output: ProcessRunner.OutputMode = .capture(includingStandardError: true),
        kubeconfig: Kubeconfig = .managed,
        budget: ClusterCommandBudget? = nil,
        preparesKubeconfig: Bool = true
    ) async throws -> ProcessRunner.Result {
        try await invoke(
            timeout: timeout, output: output, kubeconfig: kubeconfig, budget: budget,
            preparesKubeconfig: preparesKubeconfig
        ) { _ in arguments }
    }

    private func invoke(
        timeout: Duration,
        output: ProcessRunner.OutputMode,
        kubeconfig: Kubeconfig = .managed,
        budget: ClusterCommandBudget?,
        preparesKubeconfig: Bool = true,
        arguments: @escaping @Sendable (Duration) throws -> [String]
    ) async throws -> ProcessRunner.Result {
        try await ProcessRunner.offCooperativePool {
            if let budget, !budget.canLaunch { throw budget.timeoutError(containerPath) }
            if preparesKubeconfig { try prepareKubeconfig() }
            let now = budget?.now() ?? .now
            if let budget, now > budget.latestStart { throw budget.timeoutError(containerPath) }
            let available = budget.map { min(timeout, now.duration(to: $0.end)) } ?? timeout
            var environment = environment
            environment["KUBECONFIG"] = (kubeconfig == .managed ? managedKubeconfig : userKubeconfig).path
            return try spawn(
                Launch(
                    executablePath: containerPath, arguments: arguments(available), environment: environment,
                    output: output, timeout: available,
                    deadline: budget.map { .init(end: now + available, latestStart: $0.latestStart) }
                ))
        }
    }

    func validateKubeconfigPaths() throws {
        if let managed = Self.fileID(managedKubeconfig.path), managed == Self.fileID(userKubeconfig.path) {
            throw ClusterCommandError.kubeconfigAlias
        }
    }

    public func prepareKubeconfig() throws {
        try validateKubeconfigPaths()
        try FileManager.default.createDirectory(
            at: managedKubeconfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(managedKubeconfig.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            if errno == EEXIST { return }
            throw ClusterCommandError.kubeconfigNotCreated(path: managedKubeconfig.path, errno: errno)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard Self.fileID(managedKubeconfig.path) != Self.fileID(userKubeconfig.path) else {
            unlink(managedKubeconfig.path)
            throw ClusterCommandError.kubeconfigAlias
        }
        try handle.write(contentsOf: Data("apiVersion: v1\nkind: Config\n".utf8))
    }

    private static func fileID(_ path: String) -> [UInt64]? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return [UInt64(info.st_dev), info.st_ino]
    }

    private static let processRunnerSpawn: Spawn = { launch in
        if let deadline = launch.deadline {
            return try ProcessRunner.run(
                executablePath: launch.executablePath, arguments: launch.arguments, output: launch.output,
                environment: launch.environment, deadline: deadline)
        }
        return try ProcessRunner.run(
            executablePath: launch.executablePath,
            arguments: launch.arguments,
            output: launch.output,
            environment: launch.environment,
            timeout: launch.timeout
        )
    }
}

struct ClusterCommandBudget: Sendable {
    let end: ContinuousClock.Instant
    let now: @Sendable () -> ContinuousClock.Instant

    var remaining: Duration { now().duration(to: end) }
    var latestStart: ContinuousClock.Instant { end - .seconds(5) }
    var canLaunch: Bool { now() <= latestStart }

    func timeoutError(_ containerPath: String) -> ProcessRunnerError {
        .timedOut(executablePath: containerPath, seconds: 0)
    }
}
