import ContainerStackCore
import Foundation
import Testing

@testable import CStackCLI

struct DashboardDiskCLITests {
    @Test
    func dfRowsKeepCountsUnitsAndPlaceholders() throws {
        let populated = try decode(
            #"{"LayersSize":2048,"Images":[{"Id":"sha256:a"}],"Containers":[{"Id":"a","SizeRw":12}],"Volumes":[{"Name":"v","UsageData":{"Size":32}}]}"#
        )
        #expect(
            CStackCLI.diskUsageRows(populated) == [
                "TYPE\tTOTAL\tSIZE", "Images\t1\t2.0 kB", "Containers\t1\t—", "Volumes\t1\t—",
            ])
        #expect(
            try CStackCLI.diskUsageRows(decode("{}")) == [
                "TYPE\tTOTAL\tSIZE", "Images\t0\t—", "Containers\t0\t—", "Volumes\t0\t—",
            ])
    }

    private func decode(_ text: String) throws -> DockerDiskUsage {
        try JSONDecoder().decode(DockerDiskUsage.self, from: Data(text.utf8))
    }
}

extension DashboardDiskCLITests {
    @Test
    func legacyCLIListsDecodePrintedColumnsAndKeepIndependentImageRequest() async throws {
        let transport = CLIDashboardTransport()
        let client = DockerAPIClient(transport: transport)
        let container = try #require(try await client.listContainers().first)
        #expect(container.id == "aaaaaaaaaaaaaaaa")
        #expect(container.image == "busybox")
        #expect(container.state == "exited")
        #expect(container.name == "fixture")
        #expect(container.status == "Exited (0)")
        let volume = try #require(try await client.listVolumes().first)
        #expect(volume.name == "plugin")
        #expect(volume.driver == "local")
        #expect(volume.mountpoint == "/var/lib/fixture")
        let network = try #require(try await client.listNetworks().first)
        #expect(network.id == "bbbbbbbbbbbbbbbb")
        #expect(network.name == "default")
        #expect(network.driver == "bridge")
        #expect(network.subnet == "10.0.0.0/24")
        try await CStackCLI.listImages(client)
        #expect(await transport.paths == ["/containers/json?all=1", "/volumes", "/networks", "/images/json"])
    }
}

private actor CLIDashboardTransport: DockerAPITransport {
    private(set) var paths: [String] = []

    func send(request: Data) throws -> Data {
        let path = String(String(decoding: request, as: UTF8.self).split(separator: " ")[1])
        paths.append(path)
        let body: String
        switch path {
        case "/containers/json?all=1":
            body = """
                [{"Id":"aaaaaaaaaaaaaaaa","Names":["/fixture"],"Image":"busybox","State":"exited","Status":"Exited (0)",
                "SizeRw":0,"Mounts":[{"Type":"volume","Name":"plugin"}]}]
                """
        case "/volumes":
            body =
                #"{"Volumes":[{"Name":"plugin","Driver":"local","Mountpoint":"/var/lib/fixture","UsageData":{"Size":3}}]}"#
        case "/networks":
            body = """
                [{"Id":"bbbbbbbbbbbbbbbb","Name":"default","Driver":"bridge","IPAM":{"Config":[{"Subnet":"10.0.0.0/24"}]},
                  "Labels":{"com.docker.compose.project":"fixture"}}]
                """
        case "/images/json":
            body = "[]"
        default:
            throw URLError(.badURL)
        }
        return Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
}
