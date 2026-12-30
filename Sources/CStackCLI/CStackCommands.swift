import ContainerStackCore
import Darwin
import Foundation

extension CStackCLI {
    // MARK: - Commands

    static func doctor(_ invocation: CStackInvocation, client: DockerAPIClient) async {
        let configuration = runtimeConfiguration(socketPath: invocation.socketPath)
        let commands = ClusterCommands(
            containerPath: configuration.containerPath, home: FileManager.default.homeDirectoryForCurrentUser,
            environment: ProcessInfo.processInfo.environment)
        let runner = DiagnosticRunner(
            client: client,
            probe: ShellSystemProbe(containerPath: configuration.containerPath),
            socketPath: configuration.socketPath,
            bridgePath: configuration.socktainerPath,
            clusterDiagnostics: ClusterDiagnostics(commands: commands, client: client)
        )
        print(DoctorTextRenderer.render(await runner.run(checks: CheckID.cliSet)))
    }

    static func listContainers(_ client: DockerAPIClient, all: Bool) async throws {
        let containers = try await client.listContainers(all: all)
        printRow("CONTAINER ID", "IMAGE", "STATE", "NAME", "STATUS")
        for container in containers {
            printRow(
                shortID(container.id),
                container.image ?? "—",
                container.state ?? "—",
                container.name,
                container.status ?? "—"
            )
        }
    }

    static func inspect(_ client: DockerAPIClient, id: String) async throws {
        let detail = try await client.inspectContainer(id: id)
        print("ID:        \(detail.id)")
        print("Name:      \(detail.name)")
        print("Image:     \(detail.image ?? "—")")
        print("State:     \(detail.status ?? "—")")
        print("Running:   \(detail.isRunning)")
        print("Exit code: \(detail.exitCode.map(String.init) ?? "—")")
        print("Command:   \(detail.command ?? "—")")
        print("Memory:    \(detail.memoryLimitBytes.map(ByteSize.formatted) ?? "no limit reported")")
        if let project = detail.composeProject {
            print("Compose:   \(project)/\(detail.composeService ?? "—")")
        }
    }

    static func runImage(_ invocation: CStackInvocation, client: DockerAPIClient) async throws {
        let image = requireArgument(invocation, name: "image")
        let result = try await client.run(
            image: image,
            command: invocation.trailing,
            resourceLimits: nil
        )
        print(result.output, terminator: "")
        if result.exitCode != 0 {
            exit(Int32(result.exitCode))
        }
    }

    static func listImages(_ client: DockerAPIClient) async throws {
        let images = try await client.listImages()
        printRow("REPOSITORY:TAG", "IMAGE ID", "SIZE")
        for image in images {
            printRow(
                image.repositoryTags?.joined(separator: ",") ?? "<untagged>",
                shortID(image.id),
                ByteSize.formatted(image.size)
            )
        }
    }

    static func pull(_ client: DockerAPIClient, reference: String) async throws {
        let events = try await client.pullImage(reference: reference)
        for event in events {
            let status = event.status ?? ""
            guard !status.isEmpty else { continue }
            if let progress = event.progress {
                print("\(status) \(progress)")
            } else {
                print(status)
            }
        }
    }

    static func volumes(_ invocation: CStackInvocation, client: DockerAPIClient) async throws {
        switch invocation.positional.first {
        case "create":
            let name = requireArgument(invocation, name: "volume", at: 1)
            let volume = try await client.createVolume(name: name)
            print(volume.name)
        case "rm", "remove":
            let name = requireArgument(invocation, name: "volume", at: 1)
            try await client.removeVolume(name: name, force: invocation.isSet("force"))
        case "prune":
            let result = try await client.pruneVolumes()
            printPrune(result)
        default:
            let volumes = try await client.listVolumes()
            printRow("VOLUME NAME", "DRIVER", "MOUNTPOINT")
            for volume in volumes {
                printRow(volume.name, volume.driver ?? "—", volume.mountpoint ?? "—")
            }
        }
    }

    static func networks(_ invocation: CStackInvocation, client: DockerAPIClient) async throws {
        switch invocation.positional.first {
        case "create":
            let name = requireArgument(invocation, name: "network", at: 1)
            print(try await client.createNetwork(name: name))
        case "rm", "remove":
            try await client.removeNetwork(id: requireArgument(invocation, name: "network", at: 1))
        default:
            let networks = try await client.listNetworks()
            printRow("NETWORK ID", "NAME", "DRIVER", "SUBNET")
            for network in networks {
                printRow(shortID(network.id), network.name, network.driver ?? "—", network.subnet ?? "—")
            }
        }
    }

    static func diskUsage(_ client: DockerAPIClient) async throws {
        let usage = try await client.diskUsage()
        for row in diskUsageRows(usage) { print(row) }
    }

    static func diskUsageRows(_ usage: DockerDiskUsage) -> [String] {
        [
            row("TYPE", "TOTAL", "SIZE"),
            row("Images", "\(usage.images.count)", ByteSize.formatted(usage.layersSize)),
            row("Containers", "\(usage.containers.count)", "—"),
            row("Volumes", "\(usage.volumes.count)", "—"),
        ]
    }

    /// Mirrors `docker system prune`: volumes hold user data and are only removed with `--volumes`.
    static func prune(_ invocation: CStackInvocation, client: DockerAPIClient) async throws {
        let containers = try await client.pruneContainers()
        let images = try await client.pruneImages()
        var reclaimed = containers.spaceReclaimed + images.spaceReclaimed
        print("Containers removed: \(containers.deleted.count)")

        if invocation.isSet("volumes") {
            let volumes = try await client.pruneVolumes()
            reclaimed += volumes.spaceReclaimed
            print("Volumes removed: \(volumes.deleted.count)")
        } else {
            print("Volumes kept. Pass --volumes to remove unused volumes.")
        }

        print("Total reclaimed space: \(ByteSize.formatted(reclaimed))")
    }

    /// Points the Docker client at this runtime so plain `docker` and Compose need no flags.
    static func context(_ invocation: CStackInvocation) throws {
        let socketPath = invocation.socketPath ?? RuntimeProcessConfiguration.defaultSocketPath

        switch invocation.positional.first {
        case "install", "use", .none:
            try DockerCLI.installContext(socketPath: socketPath)
            print("Docker context '\(DockerContext.name)' -> unix://\(socketPath)")
        case "uninstall", "rm":
            let removed = try DockerCLI.uninstallContext()
            print(
                removed
                    ? "Docker context '\(DockerContext.name)' removed"
                    : "Docker context takeover disabled"
            )
        case "status":
            break
        case let other?:
            fputs("cstack context: unknown action '\(other)'\n", stderr)
            exit(64)
        }

        let activeContext = DockerCLI.activeContext()
        let isInstalled = try? DockerCLI.installedContexts().contains(DockerContext.name)
        if let environmentOverride = DockerCLI.contextEnvironmentConflict(
            activeContext: activeContext,
            isContextInstalled: isInstalled
        ) {
            print(
                "Docker environment override: \(environmentOverride). Unset \(environmentOverride) to use the configured context."
            )
        }

        print("Docker context: \(activeContext ?? "unknown")")
    }

    // MARK: - Helpers

    static func printPrune(_ result: DockerPruneResult) {
        print("Removed: \(result.deleted.isEmpty ? "none" : result.deleted.joined(separator: ", "))")
        print("Reclaimed space: \(ByteSize.formatted(result.spaceReclaimed))")
    }

    static func requireArgument(
        _ invocation: CStackInvocation,
        name: String,
        at index: Int = 0
    ) -> String {
        guard invocation.positional.indices.contains(index) else {
            fputs("cstack \(invocation.command): \(name) is required\n\n", stderr)
            printUsage()
            exit(64)
        }
        return invocation.positional[index]
    }

    static func shortID(_ id: String) -> String {
        ResourceIdentifier.short(id)
    }

    static func printRow(_ columns: String...) {
        print(row(columns))
    }

    private static func row(_ columns: String...) -> String {
        row(columns)
    }

    private static func row(_ columns: [String]) -> String {
        columns.joined(separator: "\t")
    }

    static func printUsage() {
        print(
            """
            Usage: cstack [--socket PATH] <command>

            Runtime:
              doctor                 Check the Docker API health gate (default)
              ping                   Check that the Docker socket responds
              version                Print the Docker engine version
              df                     Show image, container and volume disk usage
              prune [--volumes]      Remove stopped containers and unused images

            Containers:
              ps [--running]         List containers (all by default)
              inspect ID             Show container detail
              logs ID [--tail N]     Print container logs
              start|stop|restart ID  Change container state
              rm ID [--force]        Remove a container
              run IMAGE [-- CMD...]  Run an image and print its output

            Images:
              images                 List images
              pull REFERENCE         Pull an image from a registry
              rmi REFERENCE [--force]  Remove an image

            Volumes and networks:
              volumes                List volumes
              volume create NAME     Create a volume
              volume rm NAME         Remove a volume
              volume prune           Remove unused volumes
              networks               List networks
              network create NAME    Create a network
              network rm ID          Remove a network
              context [status|install|uninstall]
                                     Point the docker CLI at this runtime

            Runtime:
              runtime [restart [--yes]|stop|start]
                                     Recover the runtime when ports stop working

            Kubernetes:
              cluster ls [--json]    List clusters
              cluster create NAME [--cpus N] [--memory SIZE] [--workers SPEC]...
                      [--node-image REF] [--cni PATH|NONE] [--shared-image-store]
                                     Create a cluster
              cluster start|stop NAME
                                     Start or stop a cluster
              cluster rm NAME        Delete a cluster (no prompt)
              cluster kubeconfig NAME
                                     Write the context to ~/.containerstack/kubeconfig

            Compose:
              compose ARGS...        Run docker compose against the ContainerStack socket
            """)
    }
}
