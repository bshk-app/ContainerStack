import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardHelperBundleTests {
    @Test
    func retriesPartialConfigCachesSuccessAndInvalidatesReplacement() async throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appending(path: UUID().uuidString)
        let name = "socktainer-dns-short"
        let bundle = root.appending(path: "containers/\(name)")
        let config = bundle.appending(path: "config.json")
        try fs.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: root) }
        let reader = DashboardHelperBundleReader()
        let live: [String: DashboardHeldVM] = [name: .init(bytes: 32)]
        try Data("{".utf8).write(to: config)
        let partial = try await reader.inventory(root: root, regularNames: [], live: live)
        #expect(partial.first?.metadata == nil)
        #expect(DashboardConsumers(containers: [], networks: [], helpers: partial).heldBytes == 32)
        #expect(DashboardConsumers(containers: [], networks: [], helpers: partial).targets.isEmpty)
        try metadata("full-verified-id").write(to: config)
        let identified = try await reader.inventory(root: root, regularNames: [], live: live)
        #expect(identified.first?.metadata?.networkID == "full-verified-id")
        #expect(identified.first?.metadata?.imageDigest == "sha256:fixture")
        #expect(DashboardConsumers(containers: [], networks: [], helpers: identified).heldBytes == 32)

        try metadata("updated-within-bundle").write(to: config)
        let cached = try await reader.inventory(root: root, regularNames: [], live: [:])
        #expect(cached.first?.metadata?.networkID == "full-verified-id")
        #expect(cached.first?.running == false)
        try fs.moveItem(at: bundle, to: root.appending(path: "previous"))
        try fs.createDirectory(at: bundle, withIntermediateDirectories: false)
        try metadata("replacement").write(to: config)
        let replacement = try await reader.inventory(root: root, regularNames: [], live: live)
        #expect(replacement.first?.metadata?.networkID == "replacement")
        let collision = try await reader.inventory(root: root, regularNames: [name], live: live)
        #expect(collision.isEmpty)
        try fs.removeItem(at: bundle)
        let missing = try await reader.inventory(root: root, regularNames: [], live: [:])
        #expect(missing.isEmpty)
    }

    private func metadata(_ network: String) -> Data {
        Data(
            """
            {"labels":{"socktainer.role":"dns","socktainer.network":"\(network)"},
             "image":{"reference":"socktainer-dns:fixture","descriptor":{"digest":"sha256:fixture"}}}
            """.utf8)
    }
}
