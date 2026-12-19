import Foundation

public enum ClusterCapability: Equatable, Sendable, CustomStringConvertible {
    case capable
    case runtimeNotRunning
    case noClusterStart, probeUnavailable

    public var description: String {
        switch self {
        case .capable: "The runtime has cluster start and stop."
        case .runtimeNotRunning: "The runtime is not running. Start it to manage clusters."
        case .noClusterStart: "This runtime lacks cluster start or stop."
        case .probeUnavailable: "Could not verify the cluster commands. Try again."
        }
    }

    public func message(containerPath: String) -> String {
        guard self == .noClusterStart else { return description }
        let version = RuntimeProcessConfiguration.pinnedContainerVersion
        let prefix = "\(description) Runtime: \(containerPath). "
        if containerPath.hasSuffix("/Contents/Resources/container/bin/container") {
            return prefix + "Update ContainerStack to update its bundled runtime."
        }
        if containerPath.contains("/opt/container@\(version)/")
            || containerPath.contains("/Cellar/container@\(version)/")
        {
            return prefix + "Run brew update && brew upgrade bshk-app/tap/container@\(version)."
        }
        return prefix + "Select a runtime with Kubernetes support or update this runtime."
    }

    fileprivate enum HelpReply {
        case confirmed
        case unsupported
        case transient
    }

    static func usageNames(_ subcommand: String, in help: String) -> Bool {
        helpReply(for: subcommand, in: help) == .confirmed
    }

    fileprivate static func helpReply(for subcommand: String, in help: String) -> HelpReply {
        var hasClusterUsage = false
        for line in help.split(whereSeparator: \.isNewline) {
            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard tokens.first == "USAGE:" else { continue }
            let command = tokens.dropFirst().prefix { !"[<-".contains($0.first ?? "-") }
            if command.contains("cluster") { hasClusterUsage = true }
            if command.suffix(2).elementsEqual(["cluster", Substring(subcommand)]) {
                return .confirmed
            }
        }
        return hasClusterUsage ? .unsupported : .transient
    }
}

public actor ClusterCapabilityCache {
    public static let shared = ClusterCapabilityCache()

    private var byBuild: [String: ClusterCapability] = [:]

    public init() {}

    func value(for build: String) -> ClusterCapability? {
        byBuild[build]
    }

    func store(_ capability: ClusterCapability, for build: String) {
        byBuild[build] = capability
    }
}

extension ClusterCommands {
    public func capability() async throws -> ClusterCapability {
        try await capability(budget: nil)
    }

    func capability(budget: ClusterCommandBudget?) async throws -> ClusterCapability {
        let probe = ProcessRunner.diagnosticTimeout
        guard try await launch(["system", "status"], timeout: probe, budget: budget).status == 0 else {
            return .runtimeNotRunning
        }
        return try await clusterCommandCapability(budget: budget)
    }

    func clusterCommandCapability(budget: ClusterCommandBudget?) async throws -> ClusterCapability {
        let probe = ProcessRunner.diagnosticTimeout
        let build = try await launch(["--version"], timeout: probe, budget: budget)
        let key = "\(containerPath)\n\(build.output)"
        if build.status == 0, let known = await capabilityCache.value(for: key) {
            return known
        }
        var capability = ClusterCapability.capable
        for subcommand in ["start", "stop"] {
            let reply = try await probeHelp(for: subcommand, timeout: probe, budget: budget)
            if reply == .transient { return .probeUnavailable }
            if reply == .unsupported {
                capability = .noClusterStart
                break
            }
        }
        if build.status == 0 { await capabilityCache.store(capability, for: key) }
        return capability
    }

    private func probeHelp(
        for subcommand: String, timeout: Duration, budget: ClusterCommandBudget?
    ) async throws -> ClusterCapability.HelpReply {
        for _ in 0..<2 {
            let help: ProcessRunner.Result
            do {
                help = try await launch(["cluster", subcommand, "--help"], timeout: timeout, budget: budget)
            } catch ProcessRunnerError.timedOut where budget == nil {
                continue
            }
            guard help.status == 0 else { continue }
            let reply = ClusterCapability.helpReply(for: subcommand, in: help.output)
            if reply != .transient { return reply }
        }
        return .transient
    }
}
