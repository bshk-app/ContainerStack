import Darwin
import Foundation

public struct DashboardHelperMetadata: Equatable, Sendable {
    public let networkID: String
    public let imageReference: String?
    public let imageDigest: String?

    public init(networkID: String, imageReference: String? = nil, imageDigest: String? = nil) {
        self.networkID = networkID
        self.imageReference = imageReference
        self.imageDigest = imageDigest
    }
}

public struct DashboardHelperBundle: Equatable, Sendable {
    public let name: String
    public let metadata: DashboardHelperMetadata?
    public let running: Bool
    public let heldBytes: UInt64?

    public init(name: String, metadata: DashboardHelperMetadata?, running: Bool, heldBytes: UInt64?) {
        self.name = name
        self.metadata = metadata
        self.running = running
        self.heldBytes = heldBytes
    }
}

public actor DashboardHelperBundleReader {
    private struct Config: Decodable {
        let labels: [String: String]?
        let image: Image?
    }

    private struct Image: Decodable {
        let reference: String?
        let descriptor: Descriptor?
    }

    private struct Descriptor: Decodable { let digest: String? }

    private struct Identity: Equatable {
        let device: Int32
        let inode: UInt64
        let createdSeconds: Int
        let createdNanoseconds: Int

        init?(_ directory: URL) {
            var info = stat()
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            device = info.st_dev
            inode = info.st_ino
            createdSeconds = info.st_birthtimespec.tv_sec
            createdNanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    private struct Record {
        let identity: Identity
        let metadata: DashboardHelperMetadata?
    }

    private var cache: [URL: Record] = [:]
    private let read: @Sendable (URL) throws -> Data

    public init() {
        read = Self.readConfig
    }

    init(read: @escaping @Sendable (URL) throws -> Data) {
        self.read = read
    }

    public func inventory(
        root: URL, regularNames: Set<String>, live: [String: DashboardHeldVM]
    ) throws -> [DashboardHelperBundle] {
        let containers = root.resolvingSymlinksInPath().appending(path: "containers", directoryHint: .isDirectory)
        let previous = cache
        cache = [:]
        guard Identity(containers) != nil else { throw CocoaError(.fileReadNoSuchFile) }
        let directories = try FileManager.default.contentsOfDirectory(
            at: containers, includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("socktainer-dns-") }
        var result: [DashboardHelperBundle] = []
        for directory in directories {
            let name = directory.lastPathComponent
            guard !regularNames.contains(name), let identity = Identity(directory) else { continue }
            let record: Record? =
                if let cached = previous[directory], cached.identity == identity { cached } else {
                    lookup(directory: directory, identity: identity)
                }
            cache[directory] = record
            if let record, record.metadata == nil { continue }
            result.append(
                DashboardHelperBundle(
                    name: name, metadata: record?.metadata, running: live[name] != nil,
                    heldBytes: live[name]?.bytes))
        }
        return result.sorted { $0.name < $1.name }
    }

    private func lookup(directory: URL, identity: Identity) -> Record? {
        guard
            let data = try? read(directory.appending(path: "config.json")),
            let config = try? JSONDecoder().decode(Config.self, from: data),
            let labels = config.labels,
            Identity(directory) == identity
        else { return nil }
        guard labels["socktainer.role"] == "dns" else { return Record(identity: identity, metadata: nil) }
        guard let network = labels["socktainer.network"], !network.isEmpty else { return nil }
        return Record(
            identity: identity,
            metadata: DashboardHelperMetadata(
                networkID: network, imageReference: config.image?.reference,
                imageDigest: config.image?.descriptor?.digest)
        )
    }

    private static func readConfig(_ url: URL) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        return try handle.readToEnd() ?? Data()
    }
}
