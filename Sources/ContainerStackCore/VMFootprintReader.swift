public struct VMFootprintReader {
    public struct Identity: Equatable, Sendable {
        public let pid: Int32
        public let startSeconds: UInt64
        public let startMicroseconds: UInt64
        public let bsdName: String

        public init(pid: Int32, startSeconds: UInt64, startMicroseconds: UInt64, bsdName: String) {
            self.pid = pid
            self.startSeconds = startSeconds
            self.startMicroseconds = startMicroseconds
            self.bsdName = bsdName
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case systemCall(String, Int32)
        case invalidPath(String)
        case processGone
        case processChanged
    }

    public struct VnodePath: Equatable, Sendable {
        public let path: String
        public let isCurrent: Bool

        public init(path: String, isCurrent: Bool) {
            self.path = path
            self.isCurrent = isCurrent
        }
    }

    public protocol Boundary {
        func canonicalPath(_ path: String) throws(Failure) -> String
        func processIDs() throws(Failure) -> [Int32]
        func identity(_ pid: Int32) throws(Failure) -> Identity
        func executable(_ pid: Int32) throws(Failure) -> String
        func vnodeDescriptors(_ pid: Int32) throws(Failure) -> [Int32]
        func vnodePath(_ pid: Int32, descriptor: Int32) -> VnodePath?
        func readVnodePath(_ pid: Int32, descriptor: Int32) throws(Failure) -> VnodePath?
        func physicalFootprint(_ pid: Int32) throws(Failure) -> UInt64
    }

    public enum Owner: Equatable, Sendable {
        case verified(String)
        case unmatched
        case ambiguous([String])
        case unverified
    }

    public struct ProcessEvidence: Sendable {
        public let identity: Identity
        public let owner: Owner
        public let paths: [String]
        public let bundlePaths: [String]
        public let footprint: Result<UInt64, Failure>?
    }

    public struct Issue: Sendable {
        public let pid: Int32?
        public let failure: Failure
    }

    public struct Scan: Sendable {
        public let root: String?
        public fileprivate(set) var processes: [ProcessEvidence] = []
        public fileprivate(set) var outsideRootCount = 0
        public fileprivate(set) var issues: [Issue] = []
    }

    private static let vmBSDName = "com.apple.Virtualization.Virtua"
    private let boundary: any Boundary

    public init(boundary: any Boundary) {
        self.boundary = boundary
    }

    public init() {
        self.init(boundary: DarwinVMFootprintBoundary())
    }

    public func scan(root: String) -> Scan {
        let canonicalRoot: String
        do {
            canonicalRoot = try canonicalPath(root)
        } catch {
            return Scan(root: nil, issues: [Issue(pid: nil, failure: error)])
        }

        var scan = Scan(root: canonicalRoot)
        do {
            let rule = BundleRule(root: canonicalRoot)
            let pids = try boundary.processIDs()
            for pid in Set(pids).sorted() where pid > 0 {
                inspect(pid, rule: rule, scan: &scan)
            }
        } catch {
            scan.issues.append(Issue(pid: nil, failure: error))
        }
        return scan
    }

    private func inspect(_ pid: Int32, rule: BundleRule, scan: inout Scan) {
        let identity: Identity
        do {
            identity = try boundary.identity(pid)
        } catch {
            if error != .processGone { scan.issues.append(Issue(pid: pid, failure: error)) }
            return
        }

        do {
            let executable = try boundary.executable(pid)
            let vm = "com.apple.Virtualization.VirtualMachine"
            guard executable.hasSuffix("/\(vm).xpc/Contents/MacOS/\(vm)") else { return }
            inspectVM(identity, rule: rule, scan: &scan)
        } catch {
            if identity.bsdName == Self.vmBSDName && error != .processGone && !processHasGone(pid) {
                scan.issues.append(Issue(pid: pid, failure: error))
            }
        }
    }

    private func processHasGone(_ pid: Int32) -> Bool {
        do {
            _ = try boundary.identity(pid)
            return false
        } catch {
            return error == .processGone
        }
    }

    private func inspectVM(_ identity: Identity, rule: BundleRule, scan: inout Scan) {
        let pid = identity.pid
        let paths: [VnodePath]
        let readFailure: Failure?
        do {
            (paths, readFailure) = try readPaths(pid)
        } catch {
            guard error != .processGone else { return }
            paths = []
            readFailure = error
        }

        let inRoot = paths.filter { rule.contains($0.path) }
        let pathFailure = inRoot.isEmpty ? readFailure : nil
        let pathsComplete = pathFailure == nil
        let currentNames = Set(inRoot.lazy.filter(\.isCurrent).map(\.path))
        let matches = currentNames.sorted().compactMap { path in
            rule.nativeID(for: path).map { (id: $0, path: path) }
        }
        let ids = Set(matches.map(\.id)).sorted()
        let owner = owner(for: ids, pathsComplete: pathsComplete)

        var footprint: Result<UInt64, Failure>?
        if pathsComplete && !inRoot.isEmpty {
            do {
                footprint = .success(try boundary.physicalFootprint(pid))
            } catch {
                guard error != .processGone else { return }
                footprint = .failure(error)
            }
        }

        do throws(Failure) {
            guard try boundary.identity(pid) == identity else { throw .processChanged }
        } catch {
            guard error != .processGone else { return }
            scan.issues.append(Issue(pid: pid, failure: error))
            scan.processes.append(
                ProcessEvidence(identity: identity, owner: .unverified, paths: [], bundlePaths: [], footprint: nil))
            return
        }

        if let pathFailure {
            scan.issues.append(Issue(pid: pid, failure: pathFailure))
        }
        if pathsComplete && inRoot.isEmpty {
            scan.outsideRootCount += 1
            return
        }

        scan.processes.append(
            ProcessEvidence(
                identity: identity, owner: owner, paths: Set(paths.map(\.path)).sorted(),
                bundlePaths: matches.map(\.path), footprint: footprint))
    }

    private func owner(for ids: [String], pathsComplete: Bool) -> Owner {
        guard pathsComplete else { return .unverified }
        switch ids.count {
        case 0: return .unmatched
        case 1: return .verified(ids[0])
        default: return .ambiguous(ids)
        }
    }

    private func readPaths(_ pid: Int32) throws(Failure) -> ([VnodePath], Failure?) {
        let descriptors = try boundary.vnodeDescriptors(pid)
        var paths: [VnodePath] = []
        var firstFailure: Failure?
        for descriptor in Set(descriptors).sorted() {
            do {
                if let path = try boundary.readVnodePath(pid, descriptor: descriptor) {
                    paths.append(path)
                }
            } catch {
                if error == .processGone { throw error }
                if firstFailure == nil { firstFailure = error }
            }
        }
        return (paths, firstFailure)
    }

    private func canonicalPath(_ path: String) throws(Failure) -> String {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw .invalidPath(path) }
        return try boundary.canonicalPath(path)
    }

    private struct BundleRule {
        private static let directory: Substring = "containers"
        private static let filenames: Set<Substring> = ["rootfs.ext4", "initfs.ext4"]
        private let root: [Substring]

        init(root: String) {
            self.root = root.split(separator: "/")
        }

        func contains(_ path: String) -> Bool {
            let components = path.split(separator: "/")
            return components.count > root.count && components.starts(with: root)
        }

        func nativeID(for path: String) -> String? {
            let components = path.split(separator: "/")
            let relative = components.dropFirst(root.count)
            guard relative.count == 3, relative.first == Self.directory,
                let name = relative.last, Self.filenames.contains(name)
            else { return nil }
            return String(relative[relative.startIndex + 1])
        }
    }
}

extension VMFootprintReader.Boundary {
    public func readVnodePath(
        _ pid: Int32, descriptor: Int32
    ) throws(VMFootprintReader.Failure) -> VMFootprintReader.VnodePath? {
        guard let path = vnodePath(pid, descriptor: descriptor) else { throw .invalidPath("") }
        return path
    }
}
