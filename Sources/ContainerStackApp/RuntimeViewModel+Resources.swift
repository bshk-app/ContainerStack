import ContainerStackCore
import Foundation

@MainActor
extension RuntimeViewModel {
    var containerGroups: [ContainerGroup] {
        ContainerGroup.grouped(containers)
    }

    func start(group: ContainerGroup) async {
        guard group.sharedContainer == nil else { return }
        await withResource(group.id, message: "Starting \(group.title)…") {
            for container in group.containers where !container.isRunning && !container.isSession {
                try await self.client.startContainer(id: container.id)
            }
            self.resourceMessage = "Started \(group.title)."
            await self.refreshContainers()
        }
    }

    func stop(group: ContainerGroup) async {
        await stop(group: group, stopContainer: { try await self.client.stopContainer(id: $0) })
    }

    func stop(group: ContainerGroup, stopContainer: @escaping (String) async throws -> Void) async {
        guard group.sharedContainer == nil else { return }
        await withResource(group.id, message: "Stopping \(group.title)…", recoversRuntime: true) {
            for container in group.containers where container.isRunning {
                try await stopContainer(container.id)
            }
            self.resourceMessage = "Stopped \(group.title)."
            await self.refreshContainers()
        }
    }

    func remove(group: ContainerGroup) async {
        guard group.sharedContainer == nil else { return }
        await withResource(group.id, message: "Removing \(group.title)…") {
            for container in group.containers where !container.isSession {
                try await self.client.removeContainer(id: container.id, force: true)
            }
            self.resourceMessage = "Removed \(group.title)."
            await self.refreshContainers()
        }
    }

    func stopSharedContainer(_ container: DockerContainerSummary) async {
        guard container.isSharedContainer else { return }
        await withContainer(container, action: "Stopping", recoversRuntime: true) {
            try await self.client.stopContainer(id: container.id)
        }
    }

    func refreshVolumes(epoch: Int? = nil) async {
        let epoch = epoch ?? inventoryEpoch
        let started = beginListRequest()
        do {
            let fetched = try await client.listVolumes()
            guard acceptListSuccess(.volumes, epoch: epoch, started: started) else { return }
            volumes = fetched
            volumesErrorMessage = nil
            dashboardListCompleted(.volumes, epoch: epoch, ids: Set(volumes.map(\.name)), started: started)
        } catch {
            guard acceptListFailure(.volumes, epoch: epoch, started: started) else { return }
            volumesErrorMessage = "Volumes could not be listed: \(error)"
            dashboardListCompleted(
                .volumes, epoch: epoch, ids: nil, started: started, failureMessage: volumesErrorMessage)
        }
    }

    func refreshNetworks(epoch: Int? = nil) async {
        let epoch = epoch ?? inventoryEpoch
        let started = beginListRequest()
        do {
            let fetched = try await client.listNetworks()
            guard acceptListSuccess(.networks, epoch: epoch, started: started) else { return }
            networks = fetched
            networksErrorMessage = nil
            dashboardListCompleted(.networks, epoch: epoch, ids: Set(networks.map(\.id)), started: started)
        } catch {
            guard acceptListFailure(.networks, epoch: epoch, started: started) else { return }
            networksErrorMessage = "Networks could not be listed: \(error)"
            dashboardListCompleted(
                .networks, epoch: epoch, ids: nil, started: started, failureMessage: networksErrorMessage)
        }
    }

    func restart(container: DockerContainerSummary) async {
        guard container.inspectorActions.contains(.restart) else { return }
        await withContainer(container, action: "Restarting", completion: "Restarted \(container.name).") {
            try await self.client.restartContainer(id: container.id)
        }
    }

    func showLogs(for container: DockerContainerSummary) async {
        // Reading, not changing: logs are what someone wants most when the bridge
        // is not ours and every lifecycle call would hang.
        await withContainer(
            container,
            action: "Reading logs from",
            refreshList: false,
            mutates: false
        ) {
            let output = try await self.client.containerLogs(id: container.id, tail: 500)
            self.logsContainerName = container.name
            self.logs = output.isEmpty ? "No log output." : output
        }
    }

    func clearLogs() {
        logs = nil
        logsContainerName = nil
    }

    /// Inspector logs. Must not write `logs` — that binding presents the sheet.
    func inlineLogs(for container: DockerContainerSummary) async -> String {
        do {
            let output = try await client.containerLogs(id: container.id, tail: 500)
            return output.isEmpty ? "No log output." : output
        } catch {
            return "Logs could not be read: \(error)"
        }
    }

    func pull(reference: String) async {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        await withResource(trimmed, message: "Pulling \(trimmed)…") {
            let events = try await self.client.pullImage(reference: trimmed)
            let status = events.compactMap(\.status).last ?? "Pull complete"
            self.resourceMessage = "\(trimmed): \(status)"
            await self.refreshImages()
        }
    }

    func remove(image: DockerImageSummary) async {
        let reference = image.repositoryTags?.first ?? image.id
        await withResource(image.id, message: "Removing \(reference)…") {
            try await self.client.removeImage(reference: reference, force: true)
            self.resourceMessage = "Removed \(reference)."
            await self.refreshImages()
        }
    }

    func createVolume(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        await withResource(trimmed, message: "Creating volume \(trimmed)…") {
            _ = try await self.client.createVolume(name: trimmed)
            self.resourceMessage = "Created volume \(trimmed)."
            await self.refreshVolumes()
        }
    }

    func remove(volume: DockerVolumeSummary) async {
        await withResource(volume.name, message: "Removing volume \(volume.name)…") {
            try await self.client.removeVolume(name: volume.name, force: false)
            self.resourceMessage = "Removed volume \(volume.name)."
            await self.refreshVolumes()
        }
    }

    func createNetwork(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        await withResource(trimmed, message: "Creating network \(trimmed)…") {
            _ = try await self.client.createNetwork(name: trimmed)
            self.resourceMessage = "Created network \(trimmed)."
            await self.refreshNetworks()
        }
    }

    func remove(network: DockerNetworkSummary) async {
        await withResource(network.id, message: "Removing network \(network.name)…") {
            do {
                try await self.client.removeNetwork(id: network.id)
            } catch UnixSocketError.timedOut {
                // The bridge explains this itself when it can answer. When even that answer does not
                // arrive, silence on a network removal still has exactly one meaning here, and
                // "Timed out connecting to Docker socket" sends the person looking at the socket.
                throw NetworkRemovalWedged(network: network.name)
            }
            self.resourceMessage = "Removed network \(network.name)."
            await self.refreshNetworks()
        }
    }

    /// Removes stopped containers and unused images. Volumes are never touched here:
    /// they hold user data and are pruned separately from the Volumes screen.
    func pruneSystem() async {
        await withResource("system", message: "Reclaiming space…") {
            let containers = try await self.client.pruneContainers()
            let images = try await self.client.pruneImages()
            let reclaimed = containers.spaceReclaimed + images.spaceReclaimed
            self.resourceMessage =
                "Removed \(containers.deleted.count) stopped containers, "
                + "reclaimed \(ByteSize.formatted(reclaimed))."
            await self.refreshContainers()
            await self.refreshImages()
        }
    }

    func pruneUnusedVolumes() async {
        await withResource("volumes", message: "Removing unused volumes…") {
            let result = try await self.client.pruneVolumes()
            self.resourceMessage =
                result.deleted.isEmpty
                ? "No unused volumes to remove."
                : "Removed \(result.deleted.joined(separator: ", "))."
            await self.refreshVolumes()
        }
    }

    /// The single owner of per-container busy state. Callers describe the action
    /// and, when the container survives it, what to say afterwards.
    ///
    /// `mutates` picks the gate. A read only needs the API to answer; a change is
    /// refused while a foreign bridge holds the socket, where start and stop were
    /// measured hanging past 150s.
    func withContainer(
        _ container: DockerContainerSummary,
        action: String,
        completion: String? = nil,
        refreshList: Bool = true,
        mutates: Bool = true,
        recoversRuntime: Bool = false,
        _ body: @escaping () async throws -> Void
    ) async {
        guard mutates ? canMutate : isHealthy, !busyContainerIDs.contains(container.id) else {
            return
        }

        busyContainerIDs.insert(container.id)
        containerMessage = "\(action) \(container.name)…"
        defer { busyContainerIDs.remove(container.id) }
        let observed = lifecycle.generation

        do {
            try await body()
            containerMessage = completion
            if refreshList {
                await refreshContainers()
            }
        } catch let error
            where recoversRuntime && lifecycle.generation == observed
            && RuntimeConnectionRecovery.isStopRecoveryError(error)
        {
            // Losing the runtime's XPC connection while stopping is not a container failure: raise
            // the recovery request and let the monitor poll prove whether the API server is gone.
            // Not once a Stop has landed meanwhile: that loss is the stop, and recovering from it
            // would start the runtime the user just stopped (#70).
            runtimeRecoveryRequested = true
            containerMessage = Self.checkingRuntimeMessage
        } catch {
            containerMessage = "Container action failed: \(error)"
        }
    }

    private func withResource(
        _ id: String,
        message: String,
        recoversRuntime: Bool = false,
        _ body: @escaping () async throws -> Void
    ) async {
        guard canMutate, busyResource == nil else { return }

        busyResource = id
        resourceMessage = message
        defer { busyResource = nil }
        let observed = lifecycle.generation

        do {
            try await body()
        } catch let error
            where recoversRuntime && lifecycle.generation == observed
            && RuntimeConnectionRecovery.isStopRecoveryError(error)
        {
            runtimeRecoveryRequested = true
            resourceMessage = Self.checkingRuntimeMessage
        } catch {
            resourceMessage = "Action failed: \(error)"
        }
    }
}

extension RuntimeViewModel {
    /// Fetched per selection rather than for the whole list: it is one request per image and
    /// only the inspector shows it. Cached because an image's platform cannot change.
    func loadImageDetail(for image: DockerImageSummary) async {
        guard imageDetails[image.id] == nil else { return }
        guard let reference = image.repositoryTags?.first, !reference.isEmpty else {
            imageDetails[image.id] = .some(nil)  // untagged: inspect cannot resolve it
            return
        }
        do {
            imageDetails[image.id] = .some(try await client.inspectImage(reference: reference))
        } catch {
            // A socket/runtime failure is transient. Leaving the key absent makes
            // the next selection retry instead of caching `—` for the session.
        }
    }

    func imageDetail(for image: DockerImageSummary) -> DockerImageDetail? {
        imageDetails[image.id] ?? nil
    }
}
