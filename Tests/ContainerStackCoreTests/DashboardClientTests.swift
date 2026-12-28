import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardClientTests {
    private let target = DashboardTarget(
        requestName: "/dashboard-fixture", expectedDockerID: String(repeating: "a", count: 64))

    @Test
    func installedBridgeRepliesAndNativeRequestPath() async throws {
        let transport = StubDockerTransport(
            responses: try ["stats", "stats-second"].map {
                httpResponse(status: 200, body: try Self.fixture($0))
            })
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        let first = try await client.dashboardStats(target: target)
        let second = try await client.dashboardStats(target: target)
        #expect(first.id == target.expectedDockerID)
        #expect(second.read > first.read)
        #expect(first.memoryUsage != nil)
        #expect(first.fileCache == nil)
        #expect(
            await transport.paths
                == Array(repeating: "/containers/dashboard-fixture/stats?stream=false&one-shot=true", count: 2))
    }

    @Test
    func rejectsEmptyMalformedMismatchedAndHTTPErrorWithoutRetry() async throws {
        let transport = StubDockerTransport(responses: [
            httpResponse(status: 200, body: Data()),
            httpResponse(status: 200, body: Data(#"{"id":"x"}"#.utf8)),
            httpResponse(status: 200, body: try Self.fixture("stats")),
            httpResponse(status: 503, body: Data(#"{"message":"unavailable"}"#.utf8)),
        ])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        let other = DashboardTarget(requestName: "dashboard-fixture", expectedDockerID: "different")
        for _ in 0..<3 {
            await #expect(throws: DockerAPIError.invalidResponseBody) {
                try await client.dashboardStats(target: other)
            }
        }
        await #expect(throws: DockerAPIError.httpStatus(503, message: "unavailable")) {
            try await client.dashboardStats(target: other)
        }
        #expect(await transport.paths.count == 4)
    }

    @Test
    func inspectChecksIdentityAndUsesPositiveHostConfigMemory() async throws {
        let id = target.expectedDockerID
        let inspect = try Self.fixture("inspect")
        let transport = StubDockerTransport(responses: [
            httpResponse(status: 200, body: inspect),
            httpResponse(status: 200, body: Data(#"{"Id":"\#(id)","HostConfig":{"Memory":0}}"#.utf8)),
            httpResponse(status: 200, body: inspect),
        ])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        #expect(try await client.dashboardMemoryLimit(target: target) == 2_147_483_648)
        #expect(try await client.dashboardMemoryLimit(target: target) == nil)
        await #expect(throws: DashboardInspectError.identityMismatch) {
            try await client.dashboardMemoryLimit(
                target: .init(requestName: "dashboard-fixture", expectedDockerID: "other"))
        }
        #expect(await transport.paths == Array(repeating: "/containers/dashboard-fixture/json", count: 3))
        #expect(await transport.timeouts == [.seconds(4), .seconds(4), .seconds(4)])
    }

    @Test
    func preservesPresentZeroAndIgnoresBlockOperationsOtherThanReadAndWrite() throws {
        let bytes = Data(
            """
            {"id":"fixture","read":"2026-12-28T00:00:00Z","cpu_stats":{"cpu_usage":{"total_usage":0}},
            "networks":{"eth0":{"rx_bytes":0,"tx_bytes":0}},"blkio_stats":{"io_service_bytes_recursive":[
            {"op":"Read","value":0},{"op":"Write","value":0},{"op":"Total","value":123456}]}}
            """.utf8
        )
        let stats = try JSONDecoder().decode(DashboardStats.self, from: bytes)
        #expect(stats.counters.cpu == nil)
        #expect(stats.counters.rx == 0)
        #expect(stats.counters.tx == 0)
        #expect(stats.counters.blockRead == 0)
        #expect(stats.counters.blockWrite == 0)
        let empty = Data(
            #"{"id":"fixture","read":"2026-12-28T00:00:00Z","blkio_stats":{"io_service_bytes_recursive":[]},"networks":{}}"#
                .utf8
        )
        let noPairs = try JSONDecoder().decode(DashboardStats.self, from: empty)
        #expect(noPairs.counters.rx == nil)
        #expect(noPairs.counters.tx == nil)
        #expect(noPairs.counters.blockRead == nil)
        #expect(noPairs.counters.blockWrite == nil)
    }

    @Test
    func percentEscapesNativeNameOnBothPaths() async throws {
        let transport = StubDockerTransport(responses: [
            httpResponse(status: 200, body: try Self.fixture("stats")),
            httpResponse(status: 200, body: Data(#"{"Id":"\#(target.expectedDockerID)"}"#.utf8)),
        ])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        let escaped = DashboardTarget(
            requestName: "/name#with?reserved%chars", expectedDockerID: target.expectedDockerID)
        _ = try await client.dashboardStats(target: escaped)
        _ = try await client.dashboardMemoryLimit(target: escaped)
        #expect(
            await transport.paths == [
                "/containers/name%23with%3Freserved%25chars/stats?stream=false&one-shot=true",
                "/containers/name%23with%3Freserved%25chars/json",
            ])
        #expect(await transport.timeouts == [.seconds(4), .seconds(4)])
    }

    @Test(arguments: [false, true])
    func truncatedInspectIsRetryableTransportFailure(chunked: Bool) async throws {
        let response =
            chunked
            ? "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\na0\r\n{"
            : "HTTP/1.1 200 OK\r\nContent-Length: 160\r\n\r\n{"
        let transport = StubDockerTransport(responses: [
            Data(response.utf8), httpResponse(status: 200, body: try Self.fixture("inspect")),
        ])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        let cache = DashboardInspectCache { try await client.dashboardMemoryLimit(target: $0) }
        let vm = DashboardVM(target: target)
        await cache.configure(runtime: "runtime", visible: true, targets: [vm])

        #expect(await cache.size(for: vm) == .unknown)
        #expect(await cache.state(for: vm) == .transportFailed)
        #expect(await transport.paths.count == 1)
        #expect(await cache.size(for: vm) == .known(2_147_483_648))
        #expect(await transport.paths.count == 2)
    }

    @Test
    func truncatedStatsAreRejectedEvenWithDecodableJSON() async throws {
        let body = try Self.fixture("stats")
        let header = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count + 1)\r\n\r\n"
        let transport = StubDockerTransport(responses: [Data(header.utf8) + body])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        let sampler = DashboardSampler(hostCPUCount: 8) { try await client.dashboardStats(target: $0) }
        let vm = DashboardVM(target: target)
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])

        let round = try #require(await sampler.sample())
        #expect(round.measurements[vm]?.stats == nil)
        #expect(await transport.paths.count == 1)
    }

    @Test
    func chunkedDashboardReplyUsesTransferEncodingInsteadOfContentLength() async throws {
        let reply = Data(
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 42\r\n\r\n2\r\nOK\r\n0\r\n\r\n".utf8
        )
        let transport = StubDockerTransport(responses: [reply])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        let response = try await client.dashboardRead(path: "/_ping")

        #expect(response.body == Data("OK".utf8))
    }

    @Test
    func decodesValidFileCache() throws {
        let body = Data(
            """
            {"id":"fixture","read":"2026-12-28T00:00:00Z","memory_stats":{"usage":900,"stats":{"file":300}}}
            """.utf8
        )
        let stats = try JSONDecoder().decode(DashboardStats.self, from: body)
        #expect(stats.memoryUsage == 900)
        #expect(stats.fileCache == 300)
    }

    private static func fixture(_ name: String) throws -> Data {
        try Data(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/dashboard-\(name).json"))
    }
}
