import Foundation
import Testing

@testable import ContainerStackCore

/// The plumbing these tests cover replaced four copies of `process.run()` followed by a bare
/// `process.waitUntilExit()`. Two properties matter and neither held before: a child that never
/// exits must not block its caller forever, and a child that writes more than the pipe buffer
/// must not deadlock against the read that is supposed to collect it.
/// Serialized because one of these tests exercises the shutdown path, which kills
/// every child currently under a deadline - including a sibling test's.
@Suite("Child processes are bounded and fully drained", .serialized)
struct ProcessRunnerTests {

    @Test("captures stdout and reports a zero status")
    func capturesStandardOutput() throws {
        let result = try ProcessRunner.run(
            executablePath: "/bin/echo",
            arguments: ["hello"],
            output: .capture(includingStandardError: false),
            timeout: .seconds(5)
        )

        #expect(result.status == 0)
        #expect(result.output == "hello\n")
    }

    /// A non-zero exit is data, not an error: each caller keeps its own error type, and the one
    /// that used to discard the status is why `cstack` printed "Runtime restarted." after
    /// nothing restarted.
    @Test("a non-zero exit is returned rather than thrown")
    func reportsFailingStatusWithoutThrowing() throws {
        let result = try ProcessRunner.run(
            executablePath: "/usr/bin/false",
            timeout: .seconds(5)
        )

        #expect(result.status != 0)
    }

    @Test("stderr is merged only when the caller asks for it")
    func mergesStandardErrorOnRequest() throws {
        let missing = "/nonexistent-\(UUID().uuidString)"

        let merged = try ProcessRunner.run(
            executablePath: "/bin/ls",
            arguments: [missing],
            output: .capture(includingStandardError: true),
            timeout: .seconds(5)
        )
        let stdoutOnly = try ProcessRunner.run(
            executablePath: "/bin/ls",
            arguments: [missing],
            output: .capture(includingStandardError: false),
            timeout: .seconds(5)
        )

        #expect(merged.status != 0)
        #expect(!merged.output.isEmpty)
        #expect(stdoutOnly.output.isEmpty)
    }

    @Test(
        "each output mode keeps stdout and stderr as before, and separate capture keeps both apart",
        arguments: [
            (ProcessRunner.OutputMode.capture(includingStandardError: false), "out\n", ""),
            (.capture(includingStandardError: true), "out\nerr\n", ""),
            (.discard, "", ""),
            (.captureSeparately, "out\n", "err\n"),
        ])
    func outputModes(mode: ProcessRunner.OutputMode, output: String, errorOutput: String) throws {
        let result = try ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo out; sleep 0.1; echo err >&2"],
            output: mode,
            timeout: .seconds(5)
        )

        #expect(result.output == output)
        #expect(result.errorOutput == errorOutput)
    }

    /// The regression that wedged the app: `waitUntilExit()` has no deadline, so a hung child
    /// pinned the 3s monitor loop and left Start/Stop permanently unresponsive. Without the
    /// deadline this test does not fail — it hangs until the suite is killed.
    @Test("a child that outlives its deadline is killed and reported")
    func killsAChildThatOutlivesItsDeadline() throws {
        let started = ContinuousClock.now

        #expect(throws: ProcessRunnerError.self) {
            try ProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["30"],
                timeout: .milliseconds(300)
            )
        }

        // Generous, so a loaded CI machine cannot make this flaky, while still far below the
        // 30s the child asked for: the point is that the deadline returned control at all.
        #expect(started.duration(to: .now) < .seconds(10))
    }

    @Test func absoluteDeadlineIncludesLaunchAndKillingAnUnresponsiveChild() {
        let started = ContinuousClock.now
        let deadline = ProcessRunner.Deadline(
            end: started + .milliseconds(1400), latestStart: started + .milliseconds(300))
        var now = started + .milliseconds(200)
        var waits: [Duration] = []
        var signals: [Int32] = []
        #expect(deadline.canStart(at: now))
        #expect(!deadline.canStart(at: started + .milliseconds(301)))

        let timedOut = deadline.waitForExit(
            gracePeriod: .milliseconds(500),
            waitUntil: { cutoff in
                waits.append(now.duration(to: cutoff))
                now = cutoff
                return signals.last == SIGKILL
            },
            terminate: { signals.append(SIGTERM) },
            kill: { signals.append(SIGKILL) })

        #expect(timedOut)
        #expect(signals == [SIGTERM, SIGKILL])
        #expect(waits == [.milliseconds(200), .milliseconds(500), .milliseconds(500)])
        #expect(now == deadline.end)
    }

    @Test func absoluteDeadlineRefusesLateLaunchAndKillsIgnoringChildWithOpenOutput() async throws {
        let home = try TemporaryHome()
        let refused = home.url.appending(path: "refused")
        let childFile = home.url.appending(path: "child")
        let holderFile = home.url.appending(path: "holder")
        func pid(at path: URL) throws -> Int32 {
            try #require(Int32(String(contentsOf: path, encoding: .utf8).trimmingCharacters(in: .newlines)))
        }

        await #expect(throws: ProcessRunnerError.self) {
            try await ProcessRunner.offCooperativePool {
                try ProcessRunner.run(
                    executablePath: "/usr/bin/touch", arguments: [refused.path], output: .discard, environment: [:],
                    deadline: .init(end: .now + .seconds(8), latestStart: .now - .seconds(1)))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: refused.path))

        let paths = [childFile.path, holderFile.path]
        defer { if let holder = try? pid(at: holderFile) { kill(holder, SIGKILL) } }
        let duration = await ProcessRunner.offCooperativePool {
            let started = ContinuousClock.now
            let script = """
                trap '' TERM
                echo $$ > "$1"
                /bin/sleep 90 &
                echo $! > "$2"
                exec /bin/sleep 90
                """
            #expect(throws: ProcessRunnerError.self) {
                try ProcessRunner.run(
                    executablePath: "/bin/sh", arguments: ["-c", script, "fake"] + paths,
                    output: .captureSeparately, environment: [:], deadline: .init(end: started + .seconds(8)))
            }
            return started.duration(to: .now)
        }

        let child = try pid(at: childFile)
        let holder = try pid(at: holderFile)
        #expect(kill(child, 0) == -1)
        #expect(kill(holder, 0) == 0)
        #expect(duration < .seconds(30))
    }

    @Test func absoluteDeadlineLeavesTimeToReapAfterALateWake() {
        let started = ContinuousClock.now
        let deadline = ProcessRunner.Deadline(end: started + .seconds(2))
        var now = started
        var sentTerminate = false
        var killedAt: ContinuousClock.Instant?
        var childWasReaped = false

        let timedOut = deadline.waitForExit(
            gracePeriod: .milliseconds(500),
            waitUntil: { cutoff in
                if let killedAt {
                    childWasReaped = killedAt + .milliseconds(50) <= cutoff
                    return childWasReaped
                }
                now = cutoff + (sentTerminate ? .milliseconds(150) : .zero)
                return false
            },
            terminate: { sentTerminate = true },
            kill: { killedAt = now })

        #expect(timedOut)
        #expect(childWasReaped)
    }

    @Test("the timeout error names the binary and the deadline")
    func timeoutErrorCarriesItsContext() throws {
        do {
            _ = try ProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["30"],
                timeout: .milliseconds(200)
            )
            Issue.record("expected the deadline to fire")
        } catch let error as ProcessRunnerError {
            #expect(error == .timedOut(executablePath: "/bin/sleep", seconds: 0.2))
            #expect(error.description.contains("/bin/sleep"))
        }
    }

    /// A pipe holds ~64 KB. Draining on the calling thread only after the child exits deadlocks
    /// here: the child blocks writing into a full pipe, so it never exits, so the read never
    /// starts. 512 KB is comfortably past the buffer.
    @Test("output larger than the pipe buffer neither truncates nor deadlocks")
    func drainsOutputLargerThanThePipeBuffer() throws {
        let result = try ProcessRunner.run(
            executablePath: "/bin/dd",
            arguments: ["if=/dev/zero", "bs=1024", "count=512"],
            output: .capture(includingStandardError: false),
            timeout: .seconds(20)
        )

        #expect(result.status == 0)
        #expect(result.output.utf8.count == 512 * 1024)
    }

    @Test("a missing binary throws instead of hanging on the drain")
    func missingBinaryThrows() throws {
        #expect(throws: (any Error).self) {
            try ProcessRunner.run(
                executablePath: "/nonexistent-\(UUID().uuidString)",
                output: .capture(includingStandardError: true),
                timeout: .seconds(5)
            )
        }
    }

    @Test("a descendant that inherits stdout cannot outlive the deadline")
    func descendantHoldingPipeIsBounded() throws {
        let started = ContinuousClock.now

        let result = try ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 30 & printf done"],
            output: .capture(includingStandardError: true),
            timeout: .milliseconds(300)
        )

        #expect(result.output == "done")
        #expect(started.duration(to: .now) < .seconds(5))
    }

    /// CI on a loaded runner: the drain started after the second it was given, the reader was
    /// closed under it, and `echo hello` came back as status 0 with no output. The grace is for a
    /// descendant holding stdout open; what the child itself wrote is collected however late the
    /// drain starts, even with no grace at all.
    @Test("a drain that starts after the child exited still collects everything the child wrote")
    func lateDrainCollectsTheChildsOutput() throws {
        let started = ContinuousClock.now

        let result = try ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 30 & printf done"],
            output: .capture(includingStandardError: true),
            timeout: .seconds(5),
            gracePeriod: .zero,
            registry: BoundedChildren(),
            startDrain: { drain, body in
                // Held until `run` has seen the child go, so with no grace the bytes already in
                // the pipe are all the drain has to go on.
                Thread {
                    while !drain.isChildGone { usleep(1_000) }
                    body()
                }.start()
            }
        )

        #expect(result.output == "done")
        #expect(started.duration(to: .now) < .seconds(5))
    }

    /// The wedged children found in the field were all reparented to launchd:
    /// their spawner exited while its bounded wait was still in flight, and
    /// nothing killed them. A process about to exit has to take them with it.
    @Test("children under a deadline can be killed when their waiter gives up")
    func boundedChildrenAreTerminated() throws {
        // Its own registry: closing the shared one would refuse every bounded run after this
        // test, and the tests asserting a `.timedOut` would see `.terminatingBeforeWait`.
        let registry = BoundedChildren()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? ProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["30"],
                timeout: .seconds(30),
                registry: registry
            )
            finished.signal()
        }

        var attempts = 0
        while registry.count == 0, attempts < 500 {
            usleep(10_000)
            attempts += 1
        }
        #expect(registry.count > 0)

        #expect(ProcessRunner.terminateBoundedChildren(in: registry) > 0)

        // A 30-second sleep that returns in seconds only does so because it was
        // killed; the child outliving the call is exactly the reported bug.
        #expect(finished.wait(timeout: .now() + 5) == .success)
    }

    /// Codex found the window on #102: a child started but not yet registered was missed by a
    /// shutdown that drained an empty registry, and the helper exited before refusing it.
    @Test("a shutdown that begins while a child is being started waits for it and kills it")
    func shutdownDuringStartKillsTheChild() throws {
        let registry = BoundedChildren()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        let spawned = DispatchSemaphore(value: 0)
        let registering = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? registry.start(child) {
                try child.run()
                spawned.signal()
                registering.wait()
            }
        }
        #expect(spawned.wait(timeout: .now() + 5) == .success)

        nonisolated(unsafe) var killed = 0
        let shutDown = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            killed = ProcessRunner.terminateBoundedChildren(in: registry)
            shutDown.signal()
        }

        #expect(shutDown.wait(timeout: .now() + .milliseconds(200)) == .timedOut)
        registering.signal()
        #expect(shutDown.wait(timeout: .now() + 5) == .success)
        #expect(killed == 1)
    }

    @Test("shutdown ends an unbounded child even when it ignores SIGTERM", arguments: [false, true])
    func shutdownEndsUnboundedChild(ignoresTermination: Bool) throws {
        let registry = BoundedChildren()
        let finished = DispatchSemaphore(value: 0)
        let pidFile = URL(fileURLWithPath: "/private/tmp/claude-501/child-\(UUID().uuidString).txt")
        try FileManager.default.createDirectory(
            at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let trap = ignoresTermination ? "trap '' TERM; " : ""
        DispatchQueue.global().async {
            _ = try? ProcessRunner.run(
                executablePath: "/bin/sh",
                arguments: ["-c", "\(trap)echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"],
                timeout: nil,
                registry: registry
            )
            finished.signal()
        }
        let deadline = ContinuousClock.now + .seconds(5)
        var pid: Int32?
        while pid == nil, ContinuousClock.now < deadline {
            pid = (try? String(contentsOf: pidFile, encoding: .utf8))
                .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            usleep(10_000)
        }
        let child = try #require(pid)
        defer {
            if kill(child, 0) == 0 {
                kill(child, SIGKILL)
                _ = finished.wait(timeout: .now() + 5)
            }
        }
        #expect(registry.count == 1)
        try ProcessRunner.terminateSupervisedChildren(in: registry)
        #expect(finished.wait(timeout: .now() + 2) == .success)
        #expect(kill(child, 0) == -1)
    }

    @Test("once shutdown has begun, a bounded child is refused without being started")
    func childAfterShutdownIsNeverStarted() {
        let registry = BoundedChildren()
        ProcessRunner.terminateBoundedChildren(in: registry)
        var ran = false

        let started = registry.start(Process()) { ran = true }

        #expect(!started)
        #expect(!ran)
    }
}
