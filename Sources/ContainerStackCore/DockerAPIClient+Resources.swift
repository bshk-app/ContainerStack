import Foundation

public enum DashboardInspectError: Error, Equatable, Sendable {
    case identityMismatch
}

private struct VolumeListPayload: Decodable {
    let volumes: [DockerVolumeSummary]?

    enum CodingKeys: String, CodingKey {
        case volumes = "Volumes"
    }
}

private struct VolumeCreateRequest: Encodable {
    let name: String

    enum CodingKeys: String, CodingKey {
        case name = "Name"
    }
}

private struct NetworkCreateRequest: Encodable {
    let name: String

    enum CodingKeys: String, CodingKey {
        case name = "Name"
    }
}

private struct NetworkCreateResponse: Decodable {
    let id: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
    }
}

private struct ImageDeleteRecord: Decodable {
    let deleted: String?
    let untagged: String?

    enum CodingKeys: String, CodingKey {
        case deleted = "Deleted"
        case untagged = "Untagged"
    }
}

private struct PrunePayload: Decodable {
    let spaceReclaimed: Int64?
    let containersDeleted: [String]?
    let volumesDeleted: [String]?
    let imagesDeleted: [ImageDeleteRecord]?

    enum CodingKeys: String, CodingKey {
        case spaceReclaimed = "SpaceReclaimed"
        case containersDeleted = "ContainersDeleted"
        case volumesDeleted = "VolumesDeleted"
        case imagesDeleted = "ImagesDeleted"
    }

    var result: DockerPruneResult {
        let deleted =
            containersDeleted
            ?? volumesDeleted
            ?? imagesDeleted?.compactMap { $0.deleted ?? $0.untagged }
            ?? []
        return DockerPruneResult(spaceReclaimed: spaceReclaimed ?? 0, deleted: deleted)
    }
}

private struct ContainerStatePayload: Decodable {
    let status: String?
    let running: Bool?
    let exitCode: Int?
    let startedAt: String?
    let finishedAt: String?

    enum CodingKeys: String, CodingKey {
        case status = "Status"
        case running = "Running"
        case exitCode = "ExitCode"
        case startedAt = "StartedAt"
        case finishedAt = "FinishedAt"
    }
}

private struct ContainerConfigPayload: Decodable {
    let image: String?
    let command: [String]?
    let entrypoint: [String]?
    let labels: [String: String]?

    enum CodingKeys: String, CodingKey {
        case image = "Image"
        case command = "Cmd"
        case entrypoint = "Entrypoint"
        case labels = "Labels"
    }
}

/// Only the fields this app reads. `HostConfig` was already arriving on every inspect and
/// being discarded; the micro-VM size is the part worth keeping.
private struct ContainerHostConfigPayload: Decodable {
    let memory: Int64?
    let nanoCPUs: Int64?

    enum CodingKeys: String, CodingKey {
        case memory = "Memory"
        case nanoCPUs = "NanoCpus"
    }
}

private struct ContainerDetailPayload: Decodable {
    let id: String
    let name: String?
    let created: String?
    let image: String?
    let state: ContainerStatePayload?
    let config: ContainerConfigPayload?
    let hostConfig: ContainerHostConfigPayload?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case created = "Created"
        case image = "Image"
        case state = "State"
        case config = "Config"
        case hostConfig = "HostConfig"
    }

    var detail: DockerContainerDetail {
        let arguments = (config?.entrypoint ?? []) + (config?.command ?? [])
        return DockerContainerDetail(
            id: id,
            name: name?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? id,
            image: image ?? config?.image,
            created: created,
            status: state?.status,
            isRunning: state?.running ?? false,
            exitCode: state?.exitCode,
            startedAt: state?.startedAt,
            finishedAt: state?.finishedAt,
            command: arguments.isEmpty ? nil : arguments.joined(separator: " "),
            labels: config?.labels ?? [:],
            // Docker writes 0 for "no limit", which is not the same as a 0-byte VM.
            memoryLimitBytes: (hostConfig?.memory).flatMap { $0 > 0 ? $0 : nil },
            cpuLimit: (hostConfig?.nanoCPUs).flatMap { $0 > 0 ? Double($0) / 1_000_000_000 : nil }
        )
    }
}

private struct PullEventPayload: Decodable {
    let id: String?
    let status: String?
    let progress: String?
    let error: String?

    var event: DockerPullEvent {
        DockerPullEvent(id: id, status: status, progress: progress, error: error)
    }
}

public struct DockerImageReference: Equatable, Sendable {
    public let name: String
    public let tag: String

    public init(_ reference: String) {
        if let digestSeparator = reference.range(of: "@", options: .backwards) {
            name = String(reference[reference.startIndex..<digestSeparator.lowerBound])
            tag = String(reference[digestSeparator.upperBound...])
            return
        }

        let lastSlash = reference.range(of: "/", options: .backwards)?.upperBound ?? reference.startIndex
        if let tagSeparator = reference.range(of: ":", options: .backwards, range: lastSlash..<reference.endIndex) {
            name = String(reference[reference.startIndex..<tagSeparator.lowerBound])
            tag = String(reference[tagSeparator.upperBound...])
        } else {
            name = reference
            tag = "latest"
        }
    }
}

extension DockerAPIClient {
    /// Cheap liveness probe for status polling: one request, no version or info lookups.
    ///
    /// It retries what costs nothing to re-ask, so a refused or reset connection stops reading as
    /// a dead runtime while the caller keeps its tick. Deciding what sustained silence means is
    /// not this method's job — the monitor weighs consecutive answers in `RuntimeLivenessFilter`.
    public func ping() async throws -> Bool {
        let response = try await requestRetryingImmediateFailures(path: "/_ping")
        return String(decoding: response.body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines) == "OK"
    }

    public func listVolumes() async throws -> [DockerVolumeSummary] {
        let payload = try await decode(VolumeListPayload.self, response: request(path: "/volumes"))
        return payload.volumes ?? []
    }

    public func createVolume(name: String) async throws -> DockerVolumeSummary {
        let body = try Self.encode(VolumeCreateRequest(name: name))
        let response = try await request(method: "POST", path: "/volumes/create", body: body)
        return try await decode(DockerVolumeSummary.self, response: response)
    }

    public func removeVolume(name: String, force: Bool = false) async throws {
        let segment = Self.pathEncoded(name)
        let path = force ? "/volumes/\(segment)?force=1" : "/volumes/\(segment)"
        _ = try await request(method: "DELETE", path: path)
    }

    public func pruneVolumes() async throws -> DockerPruneResult {
        try await prune(path: "/volumes/prune")
    }

    public func listNetworks() async throws -> [DockerNetworkSummary] {
        try await decode([DockerNetworkSummary].self, response: request(path: "/networks"))
    }

    public func createNetwork(name: String) async throws -> String {
        let body = try Self.encode(NetworkCreateRequest(name: name))
        let response = try await request(method: "POST", path: "/networks/create", body: body)
        return try await decode(NetworkCreateResponse.self, response: response).id
    }

    /// Removing a network tears down its vmnet helper, so it belongs with the other lifecycle calls
    /// rather than on the 5s read default. It also has to outlast the bridge's own 60s bound on a
    /// wedged removal: on the short default the socket gave up first and the explanation the bridge
    /// had prepared — restart the runtime — never arrived.
    public func removeNetwork(id: String) async throws {
        _ = try await request(
            method: "DELETE",
            path: "/networks/\(Self.pathEncoded(id))",
            timeout: DockerAPIClient.lifecycleRequestTimeout
        )
    }

    public func diskUsage() async throws -> DockerDiskUsage {
        try await decode(DockerDiskUsage.self, response: request(path: "/system/df"))
    }

    public func dashboardDiskUsage() async throws -> DashboardDiskUsage {
        try await decode(DashboardDiskUsage.self, response: dashboardRead(path: "/system/df", timeout: .seconds(60)))
    }

    public func dashboardBuilders() async throws -> [DockerContainerSummary] {
        let filter = Self.queryEncoded(#"{"label":["com.apple.container.plugin=builder"]}"#)
        return try await decode(
            [DockerContainerSummary].self,
            response: dashboardRead(path: "/containers/json?all=1&filters=\(filter)")
        )
    }

    public func pruneContainers() async throws -> DockerPruneResult {
        try await prune(path: "/containers/prune")
    }

    public func pruneImages() async throws -> DockerPruneResult {
        try await prune(path: "/images/prune")
    }

    public func restartContainer(id: String) async throws {
        _ = try await request(
            method: "POST", path: "/containers/\(id)/restart", timeout: DockerAPIClient.lifecycleRequestTimeout)
    }

    public func listClusterNodes() async throws -> [DockerContainerSummary] {
        let filter = Self.pathEncoded(#"{"label":["com.apple.container.plugin=cluster"]}"#)
        return try await decode(
            [DockerContainerSummary].self,
            response: requestWithRetry(path: "/containers/json?all=1&filters=\(filter)")
        )
    }

    public func inspectContainer(id: String) async throws -> DockerContainerDetail {
        let response = try await request(path: "/containers/\(id)/json")
        return try await decode(ContainerDetailPayload.self, response: response).detail
    }

    /// Running image builders. socktainer leaves plugin containers out of a plain listing unless a
    /// label filter names the plugin label, and the builder carries `com.apple.container.plugin=builder`.
    static let runningBuildersPath =
        "/containers/json?filters=" + queryEncoded(#"{"label":["com.apple.container.plugin=builder"]}"#)

    public func dashboardStats(target: DashboardTarget) async throws -> DashboardStats {
        let path = "/containers/\(Self.pathEncoded(target.requestName))/stats?stream=false&one-shot=true"
        let stats = try await decode(DashboardStats.self, response: dashboardRead(path: path))
        guard stats.id == target.expectedDockerID else { throw DockerAPIError.invalidResponseBody }
        return stats
    }

    public func dashboardMemoryLimit(target: DashboardTarget) async throws -> Int64? {
        let path = "/containers/\(Self.pathEncoded(target.requestName))/json"
        let payload = try await decode(ContainerDetailPayload.self, response: dashboardRead(path: path))
        guard payload.id == target.expectedDockerID else { throw DashboardInspectError.identityMismatch }
        return payload.detail.memoryLimitBytes
    }

    func builderActivity(id: String) async throws -> BuilderActivity {
        let response = try await requestRetryingImmediateFailures(path: "/containers/\(id)/stats?stream=false")
        return try await decode(DockerStatsSample.self, response: response).activity
    }

    func builderHasRunningBuild(id: String) async throws -> Bool {
        let output = try await execOutput(id: id, command: ["buildctl", "debug", "histories", "--format", "json"])
        return try output.split(whereSeparator: \.isNewline).contains { line in
            guard let entry = try? JSONDecoder().decode(BuildHistoryEntry.self, from: Data(line.utf8)) else {
                throw DockerAPIError.invalidResponseBody
            }
            return entry.isRunning
        }
    }

    func execOutput(id: String, command: [String]) async throws -> String {
        let create = try await request(
            method: "POST",
            path: "/containers/\(id)/exec",
            body: JSONEncoder().encode(ExecCreateRequest(command: command))
        )
        let exec = try await decode(ExecCreateResponse.self, response: create).id
        let started = try await request(
            method: "POST",
            path: "/exec/\(exec)/start",
            body: Data(#"{"Detach":false,"Tty":false}"#.utf8),
            timeout: Self.gracefulStopRequestTimeout
        )
        let inspect = try await request(path: "/exec/\(exec)/json")
        guard try await decode(ExecInspectResponse.self, response: inspect).exitCode == 0 else {
            throw DockerAPIError.invalidResponseBody
        }
        return Self.decodeLogs(started.body)
    }

    func runningBuilderIDs() async throws -> [String] {
        let response = try await requestRetryingImmediateFailures(path: Self.runningBuildersPath)
        return try await decode([DockerContainerSummary].self, response: response).map(\.id)
    }

    static let clusterNodesPath =
        "/containers/json?all=1&filters=%7B%22label%22%3A%5B%22com.apple.container.plugin%3Dcluster%22%5D%7D"

    public func listClusterNodes(timeout: Duration = .seconds(5)) async throws -> [DockerContainerSummary] {
        try await decode(
            [DockerContainerSummary].self,
            response: request(method: "GET", path: Self.clusterNodesPath, timeout: timeout))
    }

    /// The diagnostic read of the micro-VM size: `requestRetryingImmediateFailures` excludes
    /// `.timedOut`, so a wedged socket is waited on once per container, not three times (NFR-002).
    func memoryLimitBytes(containerID: String) async throws -> Int64? {
        let response = try await requestRetryingImmediateFailures(path: "/containers/\(containerID)/json")
        return try await decode(ContainerDetailPayload.self, response: response).detail.memoryLimitBytes
    }

    public func containerLogs(id: String, tail: Int? = nil) async throws -> String {
        var path = "/containers/\(id)/logs?stdout=1&stderr=1"
        if let tail {
            path += "&tail=\(tail)"
        }
        let response = try await request(
            method: "GET",
            path: path,
            timeout: Self.streamingRequestTimeout
        )
        return Self.decodeLogs(response.body)
    }

    @discardableResult
    public func pullImage(reference: String) async throws -> [DockerPullEvent] {
        let image = DockerImageReference(reference)
        let path = "/images/create?fromImage=\(Self.queryEncoded(image.name))&tag=\(Self.queryEncoded(image.tag))"
        let response = try await request(
            method: "POST",
            path: path,
            timeout: Self.streamingRequestTimeout
        )

        let decoder = JSONDecoder()
        let events = DockerJSONStream.objects(in: response.body).compactMap { object in
            try? decoder.decode(PullEventPayload.self, from: object).event
        }

        if let failure = events.compactMap(\.error).first {
            throw DockerAPIError.remoteFailure(failure)
        }
        return events
    }

    public func removeImage(reference: String, force: Bool = false) async throws {
        _ = try await request(
            method: "DELETE",
            path: "/images/\(Self.pathEncoded(reference))?force=\(force ? 1 : 0)"
        )
    }

    private func prune(path: String) async throws -> DockerPruneResult {
        let response = try await request(method: "POST", path: path)
        return try await decode(PrunePayload.self, response: response).result
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw DockerAPIError.invalidRequestBody
        }
    }

    /// Names reach the request line verbatim, so every reserved character has to be escaped.
    private static func queryEncoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .dockerPathSegment) ?? value
    }

    public static func pathEncoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .dockerPathSegment) ?? value
    }
}

extension CharacterSet {
    fileprivate static let dockerPathSegment = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
}

private struct ExecCreateRequest: Encodable {
    let command: [String]
    let attachStdout = true

    private enum CodingKeys: String, CodingKey {
        case command = "Cmd"
        case attachStdout = "AttachStdout"
    }
}

private struct ExecCreateResponse: Decodable {
    let id: String

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
    }
}

private struct ExecInspectResponse: Decodable {
    let exitCode: Int

    private enum CodingKeys: String, CodingKey {
        case exitCode = "ExitCode"
    }
}

private struct BuildHistoryEntry: Decodable {
    let isRunning: Bool

    private enum Key: String, CodingKey {
        case record
        case completedAt = "CompletedAt"
    }

    init(from decoder: any Decoder) throws {
        let record = try decoder.container(keyedBy: Key.self).nestedContainer(keyedBy: Key.self, forKey: .record)
        isRunning = !record.contains(.completedAt)
    }
}
