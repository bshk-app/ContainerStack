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

        let executable = try boundary.executable(pid)
        let executableName = URL(fileURLWithPath: executable).lastPathComponent
        #expect(identity.bsdName == String(decoding: executableName.utf8.prefix(31), as: UTF8.self))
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
            try boundary.vnodePath(pid, descriptor: handle.fileDescriptor)
                == .init(path: canonicalPath, isCurrent: true))
        #expect(try boundary.identity(pid) == identity)

        try FileManager.default.removeItem(at: target)
        let unlinkedPath = try boundary.vnodePath(pid, descriptor: handle.fileDescriptor)
        #expect(unlinkedPath == .init(path: canonicalPath, isCurrent: false))
        try Data([2]).write(to: target)
        let replacedPath = try boundary.vnodePath(pid, descriptor: handle.fileDescriptor)
        #expect(replacedPath == .init(path: canonicalPath, isCurrent: false))

        let replacement = try FileHandle(forReadingFrom: target)
        defer { try? replacement.close() }
        var openFile = stat()
        try #require(fstat(replacement.fileDescriptor, &openFile) == 0)
        let hardLink = directory.appending(path: "hard-link")
        try FileManager.default.linkItem(at: target, to: hardLink)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: hardLink)
        #expect(
            !boundary.isCurrentVnodePath(
                canonicalPath, device: UInt32(bitPattern: openFile.st_dev), inode: openFile.st_ino))
    }

    @Test func exitedChildIsReportedAsGone() async throws {
        let pid = try spawnTrue()
        let boundary = DarwinVMFootprintBoundary()
        do {
            try await waitForExitWithoutReaping(pid)
        } catch {
            await ProcessRunner.offCooperativePool {
                if waitForChild(pid, options: WNOHANG) == 0 {
                    _ = kill(pid, SIGKILL)
                    _ = waitForChild(pid, options: 0)
                }
            }
            throw error
        }

        #expect(throws: VMFootprintReader.Failure.processGone) { try boundary.identity(pid) }
        #expect(throws: VMFootprintReader.Failure.processGone) { try boundary.executable(pid) }
        #expect(throws: VMFootprintReader.Failure.processGone) { try boundary.vnodeDescriptors(pid) }
        let reaped = await ProcessRunner.offCooperativePool { waitForChild(pid, options: 0) }
        try #require(reaped == pid)
        #expect(throws: VMFootprintReader.Failure.processGone) { try boundary.physicalFootprint(pid) }
        #expect(throws: VMFootprintReader.Failure.processGone) { try boundary.vnodePath(pid, descriptor: 0) }
    }

    private func spawnTrue() throws -> pid_t {
        var pid: pid_t = 0
        let result = "/usr/bin/true".withCString { executable in
            var arguments = [UnsafeMutablePointer(mutating: executable), nil]
            var environment: [UnsafeMutablePointer<CChar>?] = [nil]
            return posix_spawn(&pid, executable, nil, nil, &arguments, &environment)
        }
        try #require(result == 0)
        return pid
    }

    private func waitForExitWithoutReaping(_ pid: pid_t) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            var info = siginfo_t()
            let status = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT | WNOHANG)
            if status < 0 && errno == EINTR { continue }
            try #require(status == 0)
            if info.si_pid == pid { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("/usr/bin/true did not exit within 15 seconds")
        throw POSIXError(.ETIMEDOUT)
    }

    private func waitForChild(_ pid: pid_t, options: Int32) -> pid_t {
        var result: pid_t
        repeat {
            result = waitpid(pid, nil, options)
        } while result == -1 && errno == EINTR
        return result
    }
}
