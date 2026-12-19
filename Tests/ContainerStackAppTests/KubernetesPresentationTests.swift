import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp
@testable import ContainerStackCore

@MainActor @Suite(.serialized)
struct KubernetesPresentationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KUBERNETES_OVERVIEW_RENDER_DIR"] != nil))
    func rendersOverviewAndDoctorWithRunningAndStoppedClusters() async throws {
        let output = try #require(ProcessInfo.processInfo.environment["KUBERNETES_OVERVIEW_RENDER_DIR"])
        let root = URL(filePath: output, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let running = try clusterFixture(name: "demo")
        let stopped = try clusterFixture(
            name: "sandbox", state: "stopped", worker: "stopped", controlPlane: "stopped", apiPort: 6446)
        let stoppedByRestart = try clusterFixture(
            name: "vm", state: "stopped", worker: "stopped", controlPlane: "stopped", apiPort: 6447)
        let inventory = ClusterInventory(
            clusters: [running, stopped], nodes: Set((running.nodes + stopped.nodes).map(\.name)),
            contexts: [running.name, stopped.name])
        let docker = GatedDockerTransport(answers: [
            "/_ping": "OK",
            "/version": #"{"Version":"1.7.1","ApiVersion":"1.51"}"#,
            "/info": #"{"Architecture":"arm64","Containers":0,"Images":0}"#,
            "/images/json": "[]", "/containers/json": "[]", "/volumes": "[]", "/networks": "[]",
            "/system/df": #"{"LayersSize":0}"#,
        ])
        let runtime = RuntimeViewModel(
            socketPath: "/tmp/containerstack-render/docker.sock", client: DockerAPIClient(transport: docker))
        _ = await runtime.appRootAdvisory.fresh { nil }
        _ = await runtime.bridgeOwnerAdvisory.fresh { nil }
        await runtime.refresh()
        runtime.applyState(socketResponds: true)
        runtime.clusters = ClusterSectionModel(
            services: ClusterSectionServices(
                capability: { .capable }, list: { inventory }, checkAPI: { _ in .ready },
                run: { _, _ in }, stopForRestart: { _ in }))
        await runtime.clusters.refresh()

        let details = [
            ClusterDiagnostics.clusterDetail(stopped, status: .notReady, hasContext: true, stoppedByUser: true),
            ClusterDiagnostics.clusterDetail(
                stoppedByRestart, status: .notReady, hasContext: true),
        ]
        let doctor = DoctorViewModel {
            DiagnosticReport(
                checks: [
                    DiagnosticCheck(
                        id: .socket, verdict: .ok, summary: "Docker socket: healthy",
                        detail: nil, remedy: nil, duration: .zero),
                    DiagnosticCheck(
                        id: .versions, verdict: .ok, summary: "API version: 1.51",
                        detail: "Engine: 1.7.1\nContainers: 0\nImages: 0", remedy: nil, duration: .zero),
                    DiagnosticCheck(
                        id: .clusters, verdict: .warning, summary: "Kubernetes: 2 clusters, 0 running",
                        detail: details.joined(separator: "\n"), remedy: nil, duration: .zero),
                ],
                ranAt: Date(timeIntervalSince1970: 1_795_956_000))
        }
        doctor.appeared()
        await doctor.inFlight?.value

        _ = NSApplication.shared
        try capture(OverviewView(model: runtime) { _ in }, to: root.appending(path: "overview.png"))
        try capture(DoctorView(doctor: doctor), to: root.appending(path: "doctor.png"))
    }

    private func capture(_ view: some View, to output: URL) throws {
        let theme = AppTheme.resolve(.light)
        let host = NSHostingView(
            rootView:
                view
                .environment(\.colorScheme, .light)
                .environment(\.appTheme, theme)
                .background(theme.windowBackground))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 830, height: 720)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= 830)
        #expect(bitmap.pixelsHigh >= 720)
        #expect(png.count > 5_000)
        try png.write(to: output)
    }

    @Test func restartResultDoesNotResizeSplitViewFooter() {
        let model = RuntimeViewModel(startsRuntime: false)
        let footer = SidebarRuntimePanel(model: model)
        func height() -> CGFloat {
            NSHostingView(rootView: footer.frame(width: 210)).fittingSize.height
        }
        let before = height()
        model.clusterRestartResult = ["cs-proof-alpha: stopped in order", "cs-proof-beta: stopped in order"]
        #expect(height() == before)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func selectedStatusAndErrorUseContrastForeground(scheme: ColorScheme) throws {
        let cluster = try clusterFixture()
        let row = ClusterRow(
            cluster: cluster, state: .startFailed("Node could not start"), missing: [],
            hasContext: true, localNetworkHint: false, error: "Node could not start")
        let renderer = ImageRenderer(
            content:
                KubernetesRow(row: row, allowsActions: false, perform: { _ in }, write: {})
                .environment(\.backgroundProminence, .increased)
                .environment(\.colorScheme, scheme)
                .environment(\.appTheme, .resolve(scheme))
                .padding(8)
                .frame(width: 450, alignment: .leading)
                .background(Color(nsColor: .selectedContentBackgroundColor))
        )
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        if let directory = ProcessInfo.processInfo.environment["KUBERNETES_ROW_RENDER_DIR"] {
            let root = URL(filePath: directory, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let output = root.appending(path: scheme == .dark ? "selected-dark.png" : "selected-light.png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: output)
        }
        let redPixels = (0..<bitmap.pixelsHigh).reduce(into: 0) { count, row in
            for column in 0..<bitmap.pixelsWide {
                if let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB),
                    color.redComponent > color.greenComponent + 0.2,
                    color.redComponent > color.blueComponent + 0.15
                {
                    count += 1
                }
            }
        }
        #expect(redPixels == 0)
    }

    @Test func degradedLabelsUseTheNodeCountForAgreement() {
        #expect(ClusterRowState.degraded(0, 1).label == "Degraded: 0 of 1 node running")
        #expect(ClusterRowState.degraded(1, 2).label == "Degraded: 1 of 2 nodes running")
    }
}
