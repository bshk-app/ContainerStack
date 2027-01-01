import AppKit
import ContainerStackCore
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.serialized)
struct WelcomeRenderTests {
    @Test func rendersEveryStepInBothThemesOffscreen() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "welcome-render-\(UUID())")
        let suite = "WelcomeRenderTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = DockerContextStore(
            read: { _ in
                DockerContextReading(
                    active: "default", installed: false,
                    defaultSocket: DockerSocketStatus(target: "/var/run/docker.sock", isReachable: false))
            },
            install: { _ in }, uninstall: { false }, recordedSocketPath: { _ in nil }, repairRecord: { _ in })
        let model = RuntimeViewModel(
            socketPath: root.appending(path: "docker.sock").path, startsRuntime: false,
            dockerContextStore: store,
            dockerContextTakeoverPreference: DockerContextTakeoverPreference(defaults: defaults))
        let config = root.appending(path: "config.toml")
        let resources = ContainerResourceSettings(
            defaults: defaults, userFile: config, appRootCopy: config, processorCount: 8,
            physicalMemory: 16 * 1_024 * 1_024 * 1_024)
        let builder = ContainerResourceSettings(
            table: .build, defaults: defaults, userFile: config, appRootCopy: config)
        let shared = SharedRuntimeSettings(home: root)
        let skill = AgentSkillSettings(defaults: defaults, links: nil)
        let cli = CommandLineSettings(
            command: CStackCommand(executable: root.appending(path: "cstack")), path: { root.path })
        let doctor = DoctorViewModel(run: { DiagnosticReport(checks: [], ranAt: .distantPast) })
        _ = NSApplication.shared
        for mode in ["first", "update"] {
            for scheme in [ColorScheme.light, .dark] {
                for step in WelcomeCatalog.steps {
                    let isDashboard = step.id == "dashboard"
                    if mode == "update" {
                        defaults.set(isDashboard ? "0.15.0" : "0.10.0", forKey: WelcomeSession.lastVersionKey)
                    }
                    let session = WelcomeSession(defaults: defaults, version: isDashboard ? "0.16.0" : "0.12.0")
                    if mode == "update", isDashboard {
                        #expect(session.policy.newSteps.map(\.id) == ["dashboard"])
                        #expect(session.selected.id == "dashboard")
                    } else {
                        session.select(step.id)
                    }
                    let view = WelcomeView(session: session) { selected in
                        WelcomeControls(
                            step: selected, model: model, resources: resources, builder: builder, shared: shared,
                            commandLine: cli, skill: skill, doctor: doctor)
                    } openLocation: { _ in
                    } close: {
                    }
                    try await capture(view, defaults: defaults, scheme: scheme, name: "\(mode)-\(scheme)-\(step.id)")
                }
            }
        }

    }

    private func capture(_ view: some View, defaults: UserDefaults, scheme: ColorScheme, name: String) async throws {
        await nextOffscreenRenderTurn()
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).defaultAppStorage(defaults))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 780, height: 580)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= 780)
        #expect(bitmap.pixelsHigh >= 580)
        #expect(data.count > 5_000)
        if let output = ProcessInfo.processInfo.environment["CONTAINERSTACK_RENDER_OUTPUT"] {
            let directory = URL(filePath: output, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: "\(name).png"))
        }
    }
}

extension WelcomeRenderTests {
    @Test(.timeLimit(.minutes(3))) func ordinaryWelcomeStatesFitAndRenderInBothThemes() async throws {
        _ = NSApplication.shared
        let variants = [
            ("socket", ["unchecked", "selected", "other"]),
            ("dashboard", ["measuring", "busy", "idle", "hidden", "offline", "starting", "unknown-root"]),
            ("resources", ["default", "changed", "error", "settings-problem"]),
            ("builder", ["default", "changed"]),
            ("stacks", ["registered", "empty"]),
            ("doctor", ["not-checked", "healthy", "repair", "failed"]),
            ("cli", ["missing", "installed", "other"]),
            ("shared", ["off", "enabled", "error"]),
        ]
        for (step, states) in variants {
            for state in states {
                try await renderVariant(step: step, state: state)
            }
        }
        let overflow = try await renderVariant(step: "resources", state: "default", extraHeight: 450)
        #expect(overflow > 10)
    }

    @discardableResult
    private func renderVariant(step: String, state: String, extraHeight: CGFloat = 0) async throws -> CGFloat {
        let root = FileManager.default.temporaryDirectory.appending(path: "welcome-state-\(UUID())")
        let suite = "WelcomeState-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set("0.15.0", forKey: WelcomeSession.lastVersionKey)
        let session = WelcomeSession(defaults: defaults, version: "0.16.0")
        session.select(step)
        let fixtures = try await WelcomeRenderState(step: step, state: state, root: root, defaults: defaults)
        let shouldRender =
            extraHeight == 0 && ProcessInfo.processInfo.environment["CONTAINERSTACK_RENDER_OUTPUT"] != nil
        var maximumOverflow: CGFloat = -.infinity
        for scheme in shouldRender ? [ColorScheme.light, .dark] : [.light] {
            var overflow: CGFloat?
            let view = WelcomeView(session: session) { selected in
                if let dashboard = fixtures.dashboard {
                    WelcomeDashboardBlock(readout: dashboard, startRuntime: state == "offline" ? {} : nil)
                } else {
                    WelcomeControls(
                        step: selected, model: fixtures.model, resources: fixtures.resources, builder: fixtures.builder,
                        shared: fixtures.shared, commandLine: fixtures.cli, skill: fixtures.skill,
                        doctor: fixtures.doctor, initialRestartProblem: fixtures.restartProblem)
                }
                if extraHeight > 0 { Color.clear.frame(height: extraHeight) }
            } openLocation: { _ in
            } close: {
            } scrollOverflow: {
                overflow = $0
            }
            let name = "state-\(step)-\(state)-\(scheme)"
            if shouldRender {
                try await capture(view, defaults: defaults, scheme: scheme, name: name)
            } else {
                await nextOffscreenRenderTurn()
                let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).defaultAppStorage(defaults))
                host.frame = NSRect(x: 0, y: 0, width: 780, height: 580)
                host.layoutSubtreeIfNeeded()
                _ = host.fittingSize
                await nextOffscreenRenderTurn()
            }
            let measured = try #require(overflow, "\(name) delivered no scroll geometry")
            if extraHeight == 0 && (step, state) != ("shared", "error") {
                #expect(measured <= 1, "\(name) scrolls by \(measured) pt")
            }
            maximumOverflow = max(maximumOverflow, measured)
        }
        return maximumOverflow
    }
}

@MainActor private struct WelcomeRenderState {
    let model = RuntimeViewModel(startsRuntime: false)
    let resources: ContainerResourceSettings
    let builder: ContainerResourceSettings
    let shared: SharedRuntimeSettings
    let cli: CommandLineSettings
    let skill: AgentSkillSettings
    let doctor: DoctorViewModel
    let dashboard: WelcomeDashboardReadout?
    let restartProblem: String?

    init(step: String, state: String, root: URL, defaults: UserDefaults) async throws {
        let config = root.appending(path: "config.toml")
        let applied = root.appending(path: "applied.toml")
        resources = ContainerResourceSettings(
            defaults: defaults, userFile: config, appRootCopy: applied, processorCount: 10,
            physicalMemory: 32 << 30)
        try FileManager.default.copyItem(at: config, to: applied)
        resources.reload()
        builder = ContainerResourceSettings(
            table: .build, defaults: defaults, userFile: config, appRootCopy: applied, processorCount: 10,
            physicalMemory: 32 << 30)
        shared = SharedRuntimeSettings(home: root)
        cli = try Self.command(step == "cli" ? state : "missing", root: root)
        defaults.set(step == "cli" && state == "installed", forKey: AgentSkillSettings.key)
        skill = AgentSkillSettings(defaults: defaults, links: .init(source: root.appending(path: "skill"), home: root))
        doctor = Self.doctor(state: state)
        dashboard = step == "dashboard" ? Self.dashboard(state: state) : nil
        restartProblem = step == "resources" && state == "error" ? "Docker bridge restart failed." : nil
        switch (step, state) {
        case ("socket", "selected"): model.activeDockerContext = "containerstack"
        case ("socket", "other"): model.activeDockerContext = "desktop-linux"
        case ("resources", "changed"), ("resources", "error"):
            model.applyState(socketResponds: true)
            resources.setCPUs(8)
            #expect(resources.awaitsBridgeRestart)
        case ("resources", "settings-problem"):
            try "[container]\ncpus = not-a-number".write(to: config, atomically: true, encoding: .utf8)
            resources.reload()
            #expect(resources.problem != nil)
        case ("builder", "changed"):
            model.applyState(socketResponds: true)
            defaults.set(30, forKey: BuilderIdleStop.minutesKey)
            builder.setCPUs(3)
        case ("stacks", "registered"):
            model.applyState(socketResponds: true)
            let stack = ComposeStack(name: "shop", fileURL: root.appending(path: "compose.yaml"))
            model.stacks = [stack]
            model.stackStatuses[stack.id] = [
                "api-postgres", "autumn-redis", "autumn-db", "api", "web", "worker", "mailhog",
            ].enumerated().map { index, name in
                .init(
                    name: name, state: index < 2 ? "running" : "exited", health: nil,
                    publishedPorts: [], isRunning: index < 2)
            }
        case ("doctor", "not-checked"): break
        case ("doctor", _):
            doctor.appeared()
            await awaitDashboardValue { doctor.report != nil && !doctor.isRunning }
            if state == "failed" {
                await doctor.perform(.repairDockerContext)
                await awaitDashboardValue { doctor.report != nil && !doctor.isRunning }
                #expect(doctor.repairFailure != nil)
            }
        case ("shared", "enabled"):
            shared.bridgeStatus = .notRunning
            shared.setEnabled(true, group: "mcp-catalog")
        case ("shared", "error"):
            try FileManager.default.createDirectory(
                at: shared.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "{".write(to: shared.fileURL, atomically: true, encoding: .utf8)
            shared.reload()
        default: break
        }
        if (step, state) == ("resources", "default") || (step, state) == ("shared", "off") {
            #expect(!resources.awaitsBridgeRestart)
            #expect(!shared.awaitsBridgeRestart)
        }
    }

    private static func dashboard(state: String) -> WelcomeDashboardReadout {
        let fixture: ResourceDashboardFixture =
            switch state {
            case "offline": .offline
            case "starting": .starting
            case "unknown-root": .unknownRoot
            case "idle": .idle
            case "measuring": .first
            default: .busy
            }
        return .init(state: fixture.state, visible: state != "hidden")
    }

    private static func command(_ state: String, root: URL) throws -> CommandLineSettings {
        let link = root.appending(path: "local/cstack")
        let executable = root.appending(path: "ContainerStack.app/Contents/MacOS/cstack")
        let competing = root.appending(path: "homebrew/cstack")
        let target = state == "installed" ? executable : competing
        if state != "missing" {
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        }
        if state == "installed" {
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        }
        let settings = CommandLineSettings(
            command: .init(executable: executable, link: link),
            path: { competing.deletingLastPathComponent().path + ":" + link.deletingLastPathComponent().path },
            runAdministratorScript: { _ in
                Issue.record("The render fixture must not run an administrator script")
                return nil
            })
        if state == "other" {
            settings.perform(.replace)
            #expect(settings.problem != nil)
        }
        return settings
    }

    private static func doctor(state: String) -> DoctorViewModel {
        let checks: [(CheckID, String)] = [
            (.appRoot, "Container data directory is available"),
            (.socket, "Healthy"),
            (.foreignBridge, "Started by this app"),
            (.dockerContext, "containerstack is in use"),
        ]
        let report = DiagnosticReport(
            checks: checks.map { id, summary in
                let failed = id == .dockerContext && state != "healthy"
                return .init(
                    id: id, verdict: failed ? .warning : .ok,
                    summary: failed ? "The context points to another socket" : summary,
                    detail: nil, remedy: failed ? .repairDockerContext : nil, duration: .zero)
            },
            ranAt: Date(timeIntervalSince1970: 0))
        return DoctorViewModel(run: { report })
    }
}
