import Foundation
import Testing

@testable import ContainerStackCore

@Suite struct VMFootprintReaderTests {
    private let root = "/fixture/store"
    private let vm =
        "/System/Library/Frameworks/Virtualization.framework/XPCServices/"
        + "com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine"

    @Test func exactRootAndBundleComponents() {
        let fake = boundary()
        let root = "\(self.root)/containers/ab"
        fake.pids = [1, 2, 3, 4]
        fake.paths = [
            1: [1: "\(root)/containers/ab/rootfs.ext4"],
            2: [1: "\(root)c/containers/ab/rootfs.ext4"],
            3: [1: "\(root)/containers/abc/ab/rootfs.ext4"],
            4: [1: "\(root)/containers-other/ab/rootfs.ext4"],
        ]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.outsideRootCount == 1)
        #expect(scan.processes.map(\.owner) == [.verified("ab"), .unmatched, .unmatched])
        #expect(fake.footprintReads == [1, 3, 4])
        #expect(scan.issues.isEmpty)
    }

    @Test func canonicalizesRootAndRejectsEscapingSymlink() throws {
        let fake = boundary()
        fake.pids = [1, 2]
        let realRoot = "/fixture/canonical"
        let target = "\(realRoot)/containers/alice/rootfs.ext4"
        let escapedTarget = "/fixture/foreign/containers/bob/initfs.ext4"
        fake.canonicalPaths = [root: realRoot]
        fake.paths = [1: [1: target], 2: [1: escapedTarget]]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.root == realRoot)
        #expect(scan.outsideRootCount == 1)
        #expect(try #require(scan.processes.first).bundlePaths == [target])
        #expect(fake.footprintReads == [1])
    }

    @Test func repeatedPIDsDescriptorsAndPathsCountOneSharedVM() throws {
        let fake = boundary()
        fake.pids = [1, 1, 1]
        let path = "\(root)/containers/shared/rootfs.ext4"
        fake.paths = [1: [4: path, 8: path, 9: "\(root)/containers/shared/initfs.ext4"]]
        fake.descriptors = [4, 4, 8, 9]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        let process = try #require(scan.processes.first)
        #expect(scan.processes.count == 1)
        #expect(process.owner == .verified("shared"))
        #expect(process.bundlePaths.count == 2)
        #expect(process.footprint == .success(4096))
        #expect(fake.pathReads == [4, 8, 9])
        #expect(fake.footprintReads == [1])
    }

    @Test func unresolvedOwnersKeepEvidenceAndBytes() {
        let fake = boundary()
        fake.pids = [1, 2]
        let unmatched = "\(root)/containers/builder/custom.img"
        fake.paths = [
            1: [1: unmatched],
            2: [1: "\(root)/containers/ab/rootfs.ext4", 2: "\(root)/containers/abc/initfs.ext4"],
        ]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.processes.map(\.owner) == [.unmatched, .ambiguous(["ab", "abc"])])
        #expect(scan.processes.first?.paths == [unmatched])
        #expect(scan.processes.map(\.footprint) == [.success(4096), .success(4096)])
        #expect(fake.footprintReads == [1, 2])
    }

    @Test func reusedPIDDiscardsBytesAndOwner() throws {
        let fake = boundary()
        fake.finalIdentity = .success(
            .init(pid: 1, startSeconds: 2, startMicroseconds: 1, bsdName: FakeFootprintBoundary.vmBSDName))

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        let process = try #require(scan.processes.first)
        #expect(process.owner == .unverified)
        #expect(process.footprint == nil)
        #expect(process.bundlePaths.isEmpty)
        #expect(scan.issues.map(\.failure) == [.processChanged])
        #expect(fake.footprintReads == [1])
    }

    @Test(arguments: [true, false])
    func exitDuringFootprintOrFinalIdentityLeavesNoRecord(footprintReportsExit: Bool) {
        let fake = boundary()
        if footprintReportsExit {
            fake.footprint = .failure(.processGone)
        } else {
            fake.footprint = .failure(.systemCall("proc_pid_rusage", EPERM))
            fake.finalIdentity = .failure(.processGone)
        }

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.processes.isEmpty)
        #expect(scan.issues.isEmpty)
        #expect(scan.outsideRootCount == 0)
        #expect(fake.footprintReads == [1])
    }

    @Test(arguments: [
        VMFootprintReader.Failure.processGone,
        .systemCall("PROC_PIDLISTFDS", ESRCH),
    ])
    func exitDuringDescriptorListLeavesNoRecord(failure: VMFootprintReader.Failure) {
        let fake = boundary()
        fake.descriptorListFailure = failure
        if failure != .processGone {
            fake.finalIdentity = .failure(.processGone)
        }

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.processes.isEmpty)
        #expect(scan.issues.isEmpty)
        #expect(scan.outsideRootCount == 0)
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func unreadableFootprintPreservesVerifiedOwner() throws {
        let fake = boundary()
        let failure = VMFootprintReader.Failure.systemCall("proc_pid_rusage", EPERM)
        fake.footprint = .failure(failure)

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        let process = try #require(scan.processes.first)
        #expect(process.owner == .verified("ab"))
        #expect(process.footprint == .failure(failure))
        #expect(scan.issues.isEmpty)
    }

    @Test func unreadableBundlePathsLeaveVMUnverified() throws {
        let fake = boundary()
        fake.descriptors = [1, 2]
        fake.paths = [:]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        let process = try #require(scan.processes.first)
        #expect(process.owner == .unverified)
        #expect(process.footprint == nil)
        #expect(scan.outsideRootCount == 0)
        #expect(scan.issues.map(\.pid) == [1])
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func foreignPathsWithUnreadableDescriptorLeaveVMUnverified() throws {
        let fake = boundary()
        fake.descriptors = [1, 2]
        fake.paths = [1: [1: "/dev/null"]]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        let process = try #require(scan.processes.first)
        #expect(process.owner == .unverified)
        #expect(process.paths == ["/dev/null"])
        #expect(process.footprint == nil)
        #expect(scan.outsideRootCount == 0)
        #expect(scan.issues.map(\.pid) == [1])
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func readableForeignPathsConfirmOutsideRoot() {
        let fake = boundary()
        fake.paths = [1: [1: "/foreign/rootfs.ext4"]]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.outsideRootCount == 1)
        #expect(scan.processes.isEmpty)
        #expect(scan.issues.isEmpty)
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func readableInRootPathKeepsOwnerDespiteUnreadableDescriptor() throws {
        let fake = boundary()
        fake.descriptors = [1, 2]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        let process = try #require(scan.processes.first)
        #expect(process.owner == .verified("ab"))
        #expect(process.footprint == .success(4096))
        #expect(scan.outsideRootCount == 0)
        #expect(scan.issues.isEmpty)
    }

    @Test func closedDescriptorsDoNotPreventOutsideRootCount() {
        let fake = boundary()
        fake.descriptors = [1, 2]
        fake.paths = [:]
        fake.closedDescriptors = [1, 2]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.outsideRootCount == 1)
        #expect(scan.processes.isEmpty)
        #expect(scan.issues.isEmpty)
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func stalePathsProveRootAndOnlyCurrentPathsProveOwners() throws {
        let fake = boundary()
        let staleRoot = "\(root)/containers/stale/rootfs.ext4"
        let staleInit = "\(root)/containers/stale/initfs.ext4"
        let current = "\(root)/containers/current/rootfs.ext4"
        let replaced = "\(root)/containers/replaced/initfs.ext4"
        fake.pids = [1, 2, 3]
        fake.paths = [
            1: [1: staleRoot, 2: staleInit],
            2: [1: current, 2: replaced],
            3: [1: "/other/containers/foreign/rootfs.ext4"],
        ]
        fake.staleDescriptors = [1: [1, 2], 2: [2], 3: [1]]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.outsideRootCount == 1)
        #expect(scan.processes.map(\.owner) == [.unmatched, .verified("current")])
        #expect(scan.processes.map(\.footprint) == [.success(4096), .success(4096)])
        let unmatched = try #require(scan.processes.first)
        #expect(Set(unmatched.paths) == [staleRoot, staleInit])
        #expect(unmatched.bundlePaths.isEmpty)
        #expect(scan.processes.last?.bundlePaths == [current])
        #expect(scan.issues.isEmpty)
        #expect(fake.footprintReads == [1, 2])
    }

    @Test func unreadableExecutablesOnlyFlagCandidateVMServices() {
        let fake = boundary()
        fake.pids = [1, 2, 3]
        fake.bsdNames = [1: "chrome-native-host", 2: "WidgetsExtension"]
        let failure = VMFootprintReader.Failure.systemCall("proc_pidpath", ENOENT)
        fake.executableFailures = [1: failure, 2: failure, 3: failure]

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.issues.map(\.pid) == [3])
        #expect(scan.issues.map(\.failure) == [failure])
        #expect(scan.processes.isEmpty)
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func processChurnDoesNotHideLiveExecutableLookupErrors() {
        let fake = boundary()
        fake.pids = [1, 2, 3, 4]
        fake.identityFailures[1] = .processGone
        fake.executableFailures[2] = .processGone
        fake.executableFailures[3] = .systemCall("proc_pidpath", ENOENT)
        fake.executableFailures[4] = .systemCall("proc_pidpath", ENOENT)
        fake.followUpIdentityFailures[3] = .processGone

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.issues.map(\.pid) == [4])
        #expect(scan.issues.map(\.failure) == [.systemCall("proc_pidpath", ENOENT)])
        #expect(scan.processes.isEmpty)
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func unreadableExecutableWithReusedPIDLeavesAnIssue() {
        let fake = boundary()
        let failure = VMFootprintReader.Failure.systemCall("proc_pidpath", ENOENT)
        fake.executableFailures[1] = failure
        fake.finalIdentity = .success(
            .init(pid: 1, startSeconds: 2, startMicroseconds: 1, bsdName: "replacement"))

        let scan = VMFootprintReader(boundary: fake).scan(root: root)
        #expect(scan.issues.map(\.pid) == [1])
        #expect(scan.issues.map(\.failure) == [failure])
        #expect(scan.processes.isEmpty)
        #expect(fake.footprintReads.isEmpty)
    }

    @Test func unreadableEnumerationAndInvalidRoot() {
        let fake = boundary()
        let failure = VMFootprintReader.Failure.systemCall("proc_listpids", EACCES)
        fake.enumerationFailure = failure
        let reader = VMFootprintReader(boundary: fake)

        let scan = reader.scan(root: root)
        #expect(scan.processes.isEmpty)
        #expect(scan.issues.map(\.failure) == [failure])
        #expect(reader.scan(root: "relative").issues.map(\.failure) == [.invalidPath("relative")])
    }

    @Test func unreadableProcessAndDescriptorListLeaveScanIncomplete() {
        let fake = boundary()
        fake.pids = [1, 2, 3]
        fake.executableFailures[1] = .systemCall("proc_pidpath", EPERM)
        fake.descriptorListFailure = .systemCall("PROC_PIDLISTFDS", EPERM)
        fake.executables[3] = "/tmp/com.apple.Virtualization.VirtualMachine"
        let scan = VMFootprintReader(boundary: fake).scan(root: root)

        #expect(scan.processes.map(\.identity.pid) == [2])
        #expect(scan.processes.map(\.owner) == [.unverified])
        #expect(scan.issues.map(\.pid) == [1, 2])
        #expect(scan.outsideRootCount == 0)
        #expect(fake.footprintReads.isEmpty)
    }

    private func boundary() -> FakeFootprintBoundary {
        let fake = FakeFootprintBoundary(vmExecutable: vm)
        fake.paths = [1: [1: "\(root)/containers/ab/rootfs.ext4"]]
        return fake
    }
}

private final class FakeFootprintBoundary: VMFootprintReader.Boundary {
    typealias Failure = VMFootprintReader.Failure
    typealias Identity = VMFootprintReader.Identity

    static let vmBSDName = "com.apple.Virtualization.Virtua"
    let vmExecutable: String
    var pids: [Int32] = [1]
    var paths: [Int32: [Int32: String]] = [:]
    var staleDescriptors: [Int32: Set<Int32>] = [:]
    var bsdNames: [Int32: String] = [:]
    var canonicalPaths: [String: String] = [:]
    var descriptors: [Int32]?
    var closedDescriptors: Set<Int32> = []
    var finalIdentity: Result<Identity, Failure>?
    var footprint: Result<UInt64, Failure> = .success(4096)
    var enumerationFailure: Failure?
    var identityFailures: [Int32: Failure] = [:]
    var followUpIdentityFailures: [Int32: Failure] = [:]
    var executableFailures: [Int32: Failure] = [:]
    var executables: [Int32: String] = [:]
    var descriptorListFailure: Failure?
    private var identified: Set<Int32> = []
    private(set) var pathReads: [Int32] = []
    private(set) var footprintReads: [Int32] = []

    init(vmExecutable: String) {
        self.vmExecutable = vmExecutable
    }

    func canonicalPath(_ path: String) throws(Failure) -> String {
        canonicalPaths[path] ?? path
    }

    func processIDs() throws(Failure) -> [Int32] {
        if let enumerationFailure { throw enumerationFailure }
        return pids
    }

    func identity(_ pid: Int32) throws(Failure) -> Identity {
        if let failure = identityFailures[pid] { throw failure }
        if !identified.insert(pid).inserted {
            if let failure = followUpIdentityFailures[pid] { throw failure }
            if let finalIdentity { return try finalIdentity.get() }
        }
        return Identity(pid: pid, startSeconds: 1, startMicroseconds: 1, bsdName: bsdNames[pid] ?? Self.vmBSDName)
    }

    func executable(_ pid: Int32) throws(Failure) -> String {
        if let failure = executableFailures[pid] { throw failure }
        return executables[pid] ?? vmExecutable
    }

    func vnodeDescriptors(_ pid: Int32) throws(Failure) -> [Int32] {
        if let descriptorListFailure { throw descriptorListFailure }
        return descriptors ?? paths[pid]?.keys.sorted() ?? []
    }

    func vnodePath(_ pid: Int32, descriptor: Int32) throws(Failure) -> VMFootprintReader.VnodePath? {
        pathReads.append(descriptor)
        if closedDescriptors.contains(descriptor) { return nil }
        guard let path = paths[pid]?[descriptor] else { throw .invalidPath("") }
        return .init(path: path, isCurrent: staleDescriptors[pid]?.contains(descriptor) != true)
    }

    func physicalFootprint(_ pid: Int32) throws(Failure) -> UInt64 {
        footprintReads.append(pid)
        return try footprint.get()
    }
}
