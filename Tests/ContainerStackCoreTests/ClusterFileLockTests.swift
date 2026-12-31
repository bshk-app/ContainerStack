import Darwin
import Foundation
import Testing

@testable import ContainerStackCore

struct ClusterFileLockTests {
    @Test(arguments: [LOCK_EX, LOCK_SH])
    func aDuplicateDoesNotDelayRestartAfterUnlock(mode: Int32) throws {
        let home = try TemporaryHome()
        let descriptor = try ClusterFileLock.openLock(home: home.url, name: "cluster-restart.lock")
        let duplicate = try { () throws -> Int32 in
            defer { ClusterFileLock.release(descriptor) }
            try #require(flock(descriptor, mode | LOCK_NB) == 0)
            #expect(throws: (any Error).self) { try ClusterRestartLease(home: home.url) }
            let copy = dup(descriptor)
            try #require(copy >= 0)
            return copy
        }()
        defer { close(duplicate) }
        _ = try ClusterRestartLease(home: home.url)
    }

    @Test func siblingProcessAndCLIKeepBothContexts() async throws {
        let home = try TemporaryHome()
        let root = home.url
        let managed = home.managed
        try home.write("contexts:\n", to: managed)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = [
            "-e",
            #"""
            use strict;
            use Fcntl ':flock';
            alarm 15;
            open my $lock, '>>', 'cluster-operation.lock' or die;
            flock($lock, LOCK_EX) or die;
            open my $in, '<', 'kubeconfig' or die;
            my $text = <$in>;
            close $in;
            open my $ready, '>', 'ready' or die;
            close $ready;
            <STDIN>;
            open my $out, '>', 'kubeconfig' or die;
            print $out $text, "- name: first\n";
            close $out;
            """#,
        ]
        let directory = managed.deletingLastPathComponent()
        child.currentDirectoryURL = directory
        let gate = Pipe()
        child.standardInput = gate
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let deadline = ContinuousClock.now + .seconds(10)
        while !FileManager.default.fileExists(atPath: directory.appending(path: "ready").path) {
            try #require(child.isRunning && ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        let commands = ClusterCommands(
            containerPath: "/fixture", home: root, environment: [:],
            spawn: { _ in
                let before = try String(contentsOf: managed, encoding: .utf8)
                try (before + "- name: second\n").write(to: managed, atomically: true, encoding: .utf8)
                return .init(status: 0, output: "")
            }, lock: .init())
        let budget = ClusterCommandBudget(end: .now + .milliseconds(5100), now: { .now })
        await #expect(throws: ProcessRunnerError.self) {
            try await commands.withMutationLock(budget: budget) { Issue.record("Ran without lock") }
        }
        let waiter = Task { try await commands.start(name: "cancelled") }
        try await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        try gate.fileHandleForWriting.close()
        try await commands.writeConfig(name: "second")
        let exitDeadline = ContinuousClock.now + .seconds(20)
        while child.isRunning {
            try #require(ContinuousClock.now < exitDeadline, "The fixture child did not exit within 20 seconds")
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(child.terminationStatus == 0)
        #expect(try String(contentsOf: managed, encoding: .utf8) == "contexts:\n- name: first\n- name: second\n")
    }
}
