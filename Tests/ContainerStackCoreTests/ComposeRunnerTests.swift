import Darwin
import Foundation
import Testing

@testable import ContainerStackCore

struct ComposeRunnerTests {
    // A stack named "demo" living in /tmp/demo. `--project-directory` must resolve to /tmp/demo.
    private let stack = ComposeStack(name: "demo", fileURL: URL(fileURLWithPath: "/tmp/demo/compose.yaml"))

    /// Wraps the internal argument builder in `ComposeCommand.plan` and returns the full argument
    /// array docker would receive (including the leading `compose`), without spawning anything.
    private func planArgs(_ verb: String, _ extra: [String] = []) -> [String] {
        let args = ComposeRunner.composeArguments(for: stack, verb: verb, extra: extra)
        return ComposeCommand.plan(
            socketPath: "/tmp/c.sock",
            arguments: args,
            environment: [:],
            executableExists: { _ in true }
        ).arguments
    }

    private var prefix: [String] {
        ["compose", "--project-name", "demo", "--file", "/tmp/demo/compose.yaml", "--project-directory", "/tmp/demo"]
    }

    // MARK: - deadlines (#101)

    /// A stop is the call measured hanging when the runtime loses its XPC service, and a `down`
    /// with no deadline kept its stack busy for good. Without one this test hangs, not fails.
    @Test("a down or restart that outlives its deadline is ended and reported", arguments: ["down", "restart", "stop"])
    func stopVerbsHaveADeadline(verb: String) async throws {
        let (runner, docker) = try fakeRunner(script: "sleep 30", stopTimeout: .milliseconds(300))
        defer { try? FileManager.default.removeItem(atPath: docker) }
        let started = ContinuousClock.now

        await #expect(throws: ProcessRunnerError.timedOut(executablePath: docker, seconds: 0.3)) {
            if verb == "stop" {
                _ = try await runner.stop(stack: stack)
            } else if verb == "down" {
                _ = try await runner.down(stack: stack, removeVolumes: false)
            } else {
                _ = try await runner.restart(stack: stack)
            }
        }
        #expect(started.duration(to: .now) < .seconds(10))
    }

    @Test(arguments: ["config", "ps"])
    func reloadReadOutlivingItsDeadlineIsTerminated(verb: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let docker = directory.appending(path: "docker")
        let script = #"""
            #!/bin/sh
            trap '' TERM
            directory=${0%/*}
            case "$1" in
              leaf) echo "$$" > "$directory/leaf.pid"; exec /bin/sleep 5 ;;
              plugin) echo "$$" > "$directory/plugin.pid"; "$0" leaf & wait ;;
              *) echo "$$" > "$directory/docker.pid"; "$0" plugin & wait ;;
            esac
            """#
        try script.write(to: docker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: docker.path)
        let runner = ComposeRunner(
            socketPath: "/fixture/socket", executablePath: docker.path,
            readTimeout: .milliseconds(750))
        await #expect(throws: ProcessRunnerError.timedOut(executablePath: docker.path, seconds: 0.75)) {
            if verb == "config" {
                _ = try await runner.config(stack: stack)
            } else {
                _ = try await runner.status(stack: stack)
            }
        }
        let pids = try ["docker", "plugin", "leaf"].map { name in
            let value = try String(contentsOf: directory.appending(path: "\(name).pid"), encoding: .utf8)
            return try #require(Int32(value.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while pids.contains(where: { kill($0, 0) == 0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        for pid in pids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }

    }

    /// `up` pulls images, which can legitimately take minutes; the stop deadline is not its.
    @Test("up is not cut off by the stop deadline")
    func upIsNotBoundedByTheStopDeadline() async throws {
        let (runner, docker) = try fakeRunner(script: "sleep 1; echo up", stopTimeout: .milliseconds(300))

        defer { try? FileManager.default.removeItem(atPath: docker) }
        #expect(try await runner.up(stack: stack) == "up\n")
    }

    private func fakeRunner(script: String, stopTimeout: Duration) throws -> (ComposeRunner, String) {
        let directory = URL(fileURLWithPath: "/private/tmp/claude-501")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "fake-docker-\(UUID().uuidString).txt")
        try "#!/bin/sh\n\(script)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return (ComposeRunner(socketPath: "/tmp/c.sock", executablePath: url.path, stopTimeout: stopTimeout), url.path)
    }

    @Test("Stop keeps the stack and uses compose stop")
    func stopUsesStopVerb() async throws {
        let (runner, docker) = try fakeRunner(script: #"printf '%s\n' "$@""#, stopTimeout: .seconds(2))
        defer { try? FileManager.default.removeItem(atPath: docker) }

        let output = try await runner.stop(stack: stack)

        #expect(output.split(separator: "\n").map(String.init) == prefix + ["stop"])
    }

    // MARK: - argument construction

    @Test
    func upUsesDetachAndRemovesOrphans() {
        #expect(planArgs("up", ["--detach", "--remove-orphans"]) == prefix + ["up", "--detach", "--remove-orphans"])
    }

    @Test
    func downAddsVolumesWhenRequested() {
        #expect(planArgs("down", ["--volumes"]) == prefix + ["down", "--volumes"])
    }

    @Test
    func downOmitsVolumesByDefault() {
        #expect(planArgs("down") == prefix + ["down"])
    }

    @Test
    func configEmitsFormatJson() {
        #expect(planArgs("config", ["--format", "json"]) == prefix + ["config", "--format", "json"])
    }

    @Test
    func psEmitsFormatJsonAll() {
        #expect(planArgs("ps", ["--format", "json", "--all"]) == prefix + ["ps", "--format", "json", "--all"])
    }

    @Test
    func restartIsBare() {
        #expect(planArgs("restart") == prefix + ["restart"])
    }

    @Test
    func logsForAllServices() {
        #expect(planArgs("logs", ["--no-color", "--tail", "100"]) == prefix + ["logs", "--no-color", "--tail", "100"])
    }

    @Test
    func logsForNamedService() {
        #expect(
            planArgs("logs", ["--no-color", "--tail", "50", "webserver"]) == prefix + [
                "logs", "--no-color", "--tail", "50", "webserver",
            ])
    }

    @Test
    func globalFlagsPrecedeTheVerb() {
        // project-name -> file -> project-directory must stay in this order before the verb.
        let args = planArgs("ps", ["--format", "json", "--all"])
        let names = args.firstIndex(of: "--project-name")
        let file = args.firstIndex(of: "--file")
        let dir = args.firstIndex(of: "--project-directory")
        let verb = args.firstIndex(of: "ps")

        #expect(names != nil && file != nil && dir != nil && verb != nil)
        #expect(names! < file! && file! < dir! && dir! < verb!)
    }

    // MARK: - ps parsing

    @Test
    func parsesJSONLines() {
        let output = """
            {"Name":"demo-web-1","Service":"web","State":"running","Health":"healthy","Publishers":[{"URL":"0.0.0.0","TargetPort":3000,"PublishedPort":3000,"Protocol":"tcp"}]}
            {"Name":"demo-db-1","Service":"db","State":"exited","Health":"","Publishers":[]}
            """

        let statuses = ComposeRunner.parseStatus(output)

        #expect(
            statuses == [
                ComposeServiceStatus(
                    name: "web", state: "running", health: "healthy", publishedPorts: ["0.0.0.0:3000->3000/tcp"],
                    isRunning: true),
                ComposeServiceStatus(name: "db", state: "exited", health: nil, publishedPorts: [], isRunning: false),
            ])
    }

    @Test
    func parsesSingleArray() {
        let output = """
            [{"Name":"demo-web-1","Service":"web","State":"running","Health":"healthy","Publishers":[
              {"URL":"0.0.0.0","TargetPort":3000,"PublishedPort":3000,"Protocol":"tcp"}]},{"Name":"demo-db-1","Service":"db","State":"exited","Health":"","Publishers":[
              ]}]
            """

        let statuses = ComposeRunner.parseStatus(output)

        #expect(statuses.count == 2)
        #expect(
            statuses[0]
                == ComposeServiceStatus(
                    name: "web", state: "running", health: "healthy", publishedPorts: ["0.0.0.0:3000->3000/tcp"],
                    isRunning: true))
        #expect(
            statuses[1]
                == ComposeServiceStatus(name: "db", state: "exited", health: nil, publishedPorts: [], isRunning: false))
    }

    @Test
    func skipsUnpublishedPortsAndMissingHealth() {
        let output = """
            {"Name":"demo-db-1","Service":"db","State":"running","Publishers":[{"URL":"0.0.0.0","TargetPort":5432,"PublishedPort":0,"Protocol":"tcp"}]}
            """

        let statuses = ComposeRunner.parseStatus(output)

        // No Health key -> nil; PublishedPort 0 -> dropped, leaving no published ports.
        #expect(
            statuses == [
                ComposeServiceStatus(name: "db", state: "running", health: nil, publishedPorts: [], isRunning: true)
            ])
    }

    @Test
    func defaultsMissingUrlToWildcard() {
        let output = """
            {"Name":"demo-web-1","Service":"web","State":"running","Publishers":[{"TargetPort":80,"PublishedPort":8080,"Protocol":"tcp"}]}
            """

        let statuses = ComposeRunner.parseStatus(output)

        #expect(
            statuses == [
                ComposeServiceStatus(
                    name: "web", state: "running", health: nil, publishedPorts: ["0.0.0.0:8080->80/tcp"],
                    isRunning: true)
            ])
    }

    @Test
    func treatsEmptyHealthAsNone() {
        let output = """
            {"Name":"demo-web-1","Service":"web","State":"running","Health":"","Publishers":[]}
            """

        let statuses = ComposeRunner.parseStatus(output)

        #expect(
            statuses == [
                ComposeServiceStatus(name: "web", state: "running", health: nil, publishedPorts: [], isRunning: true)
            ])
    }

    @Test
    func mapsRunningState() {
        // isRunning is true only when state == "running".
        let output = """
            {"Name":"a-1","Service":"a","State":"running","Publishers":[]}
            {"Name":"b-1","Service":"b","State":"exited","Publishers":[]}
            {"Name":"c-1","Service":"c","State":"restarting","Publishers":[]}
            """

        let statuses = ComposeRunner.parseStatus(output)

        #expect(statuses.map(\.isRunning) == [true, false, false])
    }

    @Test
    func skipsStrayNonJsonLines() {
        // Combined stdout/stderr may interleave a Compose warning before the JSON Lines objects.
        let output = """
            WARN[0000] /tmp/demo/compose.yaml: `version` is obsolete
            {"Name":"demo-web-1","Service":"web","State":"running","Health":"healthy","Publishers":[]}
            """

        let statuses = ComposeRunner.parseStatus(output)

        #expect(
            statuses == [
                ComposeServiceStatus(
                    name: "web", state: "running", health: "healthy", publishedPorts: [], isRunning: true)
            ])
    }

    @Test
    func emptyOutputYieldsNoStatuses() {
        #expect(ComposeRunner.parseStatus("") == [])
        #expect(ComposeRunner.parseStatus("   \n  ") == [])
    }

    // MARK: - validation temp file

    @Test
    func validationTempNameIsUniquePerCall() {
        let first = ComposeRunner.validationTempName()
        let second = ComposeRunner.validationTempName()

        #expect(first != second)
    }

    @Test
    func validationTempNameIsHiddenYaml() {
        let name = ComposeRunner.validationTempName()

        #expect(name.hasPrefix(".containerstack-validate."))
        #expect(name.hasSuffix(".yaml"))
        // The compose file itself must never be the target of the validation write.
        #expect(name != stack.fileURL.lastPathComponent)
    }

    /// A project name is unbounded, so carrying it here would let a long one breach the 255-byte
    /// filename limit and fail a save that used to work.
    @Test
    func validationTempNameLengthDoesNotDependOnTheProjectName() {
        #expect(ComposeRunner.validationTempName().utf8.count < 255)
    }
}
