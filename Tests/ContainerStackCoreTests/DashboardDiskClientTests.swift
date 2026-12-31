import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardDiskClientTests {
    @Test
    func diskAndStoppedBuildersUseIndependentByteTransport() async throws {
        let legacy = StubDockerTransport(responses: [])
        let dashboard = StubDockerTransport(responses: [
            httpResponse(status: 200, body: Data(#"{"LayersSize":0,"Volumes":[]}"#.utf8)),
            httpResponse(status: 200, body: Data(#"[{"Id":"builder","State":"exited","Mounts":[]}]"#.utf8)),
        ])
        let client = DockerAPIClient(transport: legacy, dashboardTransport: dashboard)
        let disk = try await client.dashboardDiskUsage()
        #expect(disk.layersSize == 0)
        #expect(disk.images == nil)
        #expect(disk.containers == nil)
        #expect(disk.volumes == [])
        let builder = try #require(try await client.dashboardBuilders().first)
        #expect(builder.id == "builder")
        #expect(!builder.isRunning)
        #expect(builder.mounts == [])
        #expect(await legacy.paths.isEmpty)
        #expect(
            await dashboard.paths == [
                "/system/df",
                "/containers/json?all=1&filters=%7B%22label%22%3A%5B%22com.apple.container.plugin%3Dbuilder%22%5D%7D",
            ])
        #expect(await dashboard.timeouts == [.seconds(60), .seconds(4)])
    }
}

extension DashboardDiskClientTests {
    @Test
    func legacyCreateAndPluginReadersPreserveTheirPathsAndTimeouts() async throws {
        let legacy = #"[{"Id":"node","Names":["/node"],"State":"exited"}]"#
        let extended = #"[{"Id":"node","Names":["/node"],"State":"exited","Mounts":[],"SizeRw":0}]"#
        let transport = StubDockerTransport(results: [
            .success(jsonResponse(#"{"Name":"data","Driver":"local","Mountpoint":"/data"}"#, status: 201)),
            .failure(UnixSocketError.timedOut),
            .success(jsonResponse(legacy)), .success(jsonResponse(legacy)), .success(jsonResponse(extended)),
            .success(jsonResponse(legacy)), .success(jsonResponse(extended)),
        ])
        let client = DockerAPIClient(transport: transport, retryPolicy: .init(maxAttempts: 2, delay: .zero))
        let created = try await client.createVolume(name: "data")
        #expect(created.name == "data")
        #expect(created.usageData == nil)
        let retriedPath = try await client.listClusterNodes()
        #expect(retriedPath.first?.name == "node")
        #expect(retriedPath.first?.mounts == nil)
        let timedLegacy = try await client.listClusterNodes(timeout: .seconds(2))
        let timedExtended = try await client.listClusterNodes(timeout: .seconds(2))
        #expect(timedLegacy.first?.id == timedExtended.first?.id)
        #expect(timedExtended.first?.mounts == [])
        #expect(timedExtended.first?.sizeRw == 0)
        #expect(try await client.runningBuilderIDs() == ["node"])
        #expect(try await client.runningBuilderIDs() == ["node"])
        #expect(
            await transport.paths == [
                "/volumes/create", DockerAPIClient.clusterNodesPath, DockerAPIClient.clusterNodesPath,
                DockerAPIClient.clusterNodesPath, DockerAPIClient.clusterNodesPath, DockerAPIClient.runningBuildersPath,
                DockerAPIClient.runningBuildersPath,
            ])
        #expect(Array(await transport.timeouts.dropFirst(3).prefix(2)) == [.seconds(2), .seconds(2)])
    }

    @Test
    func dashboardDiskFailuresUseOneRequestEach() async throws {
        let truncated = Data("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n{}".utf8)
        let transport = StubDockerTransport(results: [
            .failure(URLError(.timedOut)), .success(truncated),
            .success(jsonResponse(#"{"message":"disk failed"}"#, status: 500)),
            .success(jsonResponse("{")),
        ])
        let client = DockerAPIClient(transport: transport, dashboardTransport: transport)
        await #expect(throws: URLError(.timedOut)) { try await client.dashboardDiskUsage() }
        await #expect(throws: URLError(.networkConnectionLost)) { try await client.dashboardDiskUsage() }
        await #expect(throws: DockerAPIError.httpStatus(500, message: "disk failed")) {
            try await client.dashboardDiskUsage()
        }
        await #expect(throws: DockerAPIError.invalidResponseBody) { try await client.dashboardDiskUsage() }
        #expect(await transport.paths == Array(repeating: "/system/df", count: 4))
    }
}
