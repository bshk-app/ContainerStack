import Darwin
import Foundation
import Testing

@testable import ContainerStackCore

@Suite struct DarwinVMFootprintBoundaryTests {
    @Test func readsIdentityExecutableDescriptorAndFootprintForThisProcess() throws {
        let boundary = DarwinVMFootprintBoundary()
        let pid = getpid()
        let identity = try boundary.identity(pid)
        #expect(identity.pid == pid)
        #expect(identity.startSeconds > 0)
        #expect(!identity.bsdName.isEmpty)

        let executable = try boundary.executable(pid)
        #expect(executable.hasPrefix("/"))
        #expect(FileManager.default.isExecutableFile(atPath: executable))
        #expect(try boundary.physicalFootprint(pid) > 0)

        let directory = FileManager.default.temporaryDirectory.appending(path: "footprint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let target = directory.appending(path: "target")
        let alias = directory.appending(path: "alias")
        try Data([1]).write(to: target)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        let handle = try FileHandle(forReadingFrom: alias)
        defer { try? handle.close() }

        let canonicalPath = try boundary.canonicalPath(target.path)
        #expect(try boundary.vnodeDescriptors(pid).contains(handle.fileDescriptor))
        #expect(
            boundary.vnodePath(pid, descriptor: handle.fileDescriptor) == .init(path: canonicalPath, isCurrent: true))
        #expect(try boundary.identity(pid) == identity)

        try FileManager.default.removeItem(at: target)
        let unlinkedPath = boundary.vnodePath(pid, descriptor: handle.fileDescriptor)
        #expect(unlinkedPath == .init(path: canonicalPath, isCurrent: false))
        try Data([2]).write(to: target)
        let replacedPath = boundary.vnodePath(pid, descriptor: handle.fileDescriptor)
        #expect(replacedPath == .init(path: canonicalPath, isCurrent: false))
    }
}
