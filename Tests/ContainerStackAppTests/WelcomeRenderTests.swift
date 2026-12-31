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

        if ProcessInfo.processInfo.environment["CONTAINERSTACK_RENDER_OUTPUT"] != nil {
            defaults.set("0.15.0", forKey: WelcomeSession.lastVersionKey)
            let session = WelcomeSession(defaults: defaults, version: "0.16.0")
            for frame in [ResourceDashboardFixture.busy, .idle] {
                let view = WelcomeView(session: session) { _ in
                    WelcomeDashboardCard(readout: .init(state: frame.state, visible: true))
                } openLocation: { _ in
                } close: {
                }
                try await capture(
                    view, defaults: defaults, scheme: .light, name: "update-light-dashboard-\(frame.rawValue)")
            }
        }
    }

    private func capture(_ view: some View, defaults: UserDefaults, scheme: ColorScheme, name: String) async throws {
        await nextOffscreenRenderTurn()
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme).defaultAppStorage(defaults))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 520)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= 760)
        #expect(bitmap.pixelsHigh >= 520)
        #expect(data.count > 5_000)
        if let output = ProcessInfo.processInfo.environment["CONTAINERSTACK_RENDER_OUTPUT"] {
            let directory = URL(filePath: output, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: "\(name).png"))
        }
    }
}
