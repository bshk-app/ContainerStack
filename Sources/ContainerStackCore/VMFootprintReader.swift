public struct VMFootprintReader {
    public struct Identity: Equatable, Sendable {
        public let pid: Int32
        public let startSeconds: UInt64
        public let startMicroseconds: UInt64

        public init(pid: Int32, startSeconds: UInt64, startMicroseconds: UInt64) {
            self.pid = pid
            self.startSeconds = startSeconds
            self.startMicroseconds = startMicroseconds
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case systemCall(String, Int32)
        case invalidPath(String)
        case processChanged
    }

    public protocol Boundary {
        func canonicalPath(_ path: String) throws(Failure) -> String
        func processIDs() throws(Failure) -> [Int32]
        func identity(_ pid: Int32) throws(Failure) -> Identity
        func executable(_ pid: Int32) throws(Failure) -> String
        func vnodeDescriptors(_ pid: Int32) throws(Failure) -> [Int32]
        func vnodePath(_ pid: Int32, descriptor: Int32) throws(Failure) -> String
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
        do {
            let identity = try boundary.identity(pid)
            let executable = try boundary.executable(pid)
            let vm = "com.apple.Virtualization.VirtualMachine"
            guard executable.hasSuffix("/\(vm).xpc/Contents/MacOS/\(vm)") else { return }
            inspectVM(identity, rule: rule, scan: &scan)
        } catch {
            scan.issues.append(Issue(pid: pid, failure: error))
        }
    }

    private func inspectVM(_ identity: Identity, rule: BundleRule, scan: inout Scan) {
        let pid = identity.pid
        let paths = readPaths(pid, scan: &scan)
        let inRoot = paths.canonical.filter(rule.contains)
        let matches = inRoot.compactMap { path in rule.nativeID(for: path).map { (id: $0, path: path) } }
        let ids = Set(matches.map(\.id)).sorted()
        let owner = owner(for: ids, pathsComplete: paths.complete)

        var footprint: Result<UInt64, Failure>?
        if paths.complete && !inRoot.isEmpty {
            do {
                footprint = .success(try boundary.physicalFootprint(pid))
            } catch {
                footprint = .failure(error)
                scan.issues.append(Issue(pid: pid, failure: error))
            }
        }

        do throws(Failure) {
            guard try boundary.identity(pid) == identity else { throw .processChanged }
        } catch {
            scan.issues.append(Issue(pid: pid, failure: error))
            scan.processes.append(
                ProcessEvidence(identity: identity, owner: .unverified, paths: [], bundlePaths: [], footprint: nil))
            return
        }

        if paths.complete && inRoot.isEmpty {
            scan.outsideRootCount += 1
            return
        }

        scan.processes.append(
            ProcessEvidence(
                identity: identity, owner: owner, paths: paths.observed,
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

    private struct Paths {
        var observed: [String] = []
        var canonical: [String] = []
        var complete = true
    }

    private func readPaths(_ pid: Int32, scan: inout Scan) -> Paths {
        let initialIssueCount = scan.issues.count
        var observed: Set<String> = []
        var canonical: Set<String> = []
        do {
            let descriptors = try boundary.vnodeDescriptors(pid)
            for descriptor in Set(descriptors).sorted() {
                do {
                    let path = try boundary.vnodePath(pid, descriptor: descriptor)
                    if observed.insert(path).inserted {
                        canonical.insert(try canonicalPath(path))
                    }
                } catch {
                    scan.issues.append(Issue(pid: pid, failure: error))
                }
            }
        } catch {
            scan.issues.append(Issue(pid: pid, failure: error))
        }
        return Paths(
            observed: observed.sorted(), canonical: canonical.sorted(), complete: scan.issues.count == initialIssueCount
        )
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
