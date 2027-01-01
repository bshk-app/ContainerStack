import ContainerStackCore
import SwiftUI

enum DashboardDestination: String, CaseIterable, Hashable, Identifiable {
    case overview
    case containers
    case images
    case volumes
    case networks
    case stacks
    case kubernetes
    case doctor

    var id: Self { self }

    static func welcomeRoute(for step: String) -> Self? {
        switch step {
        case "socket", "dashboard": .overview
        case "doctor": .doctor
        case "stacks": .stacks
        default: nil
        }
    }

    var title: String {
        switch self {
        case .overview: "Dashboard"
        case .containers: "Containers"
        case .images: "Images"
        case .volumes: "Volumes"
        case .networks: "Networks"
        case .stacks: "Stacks"
        case .kubernetes: "Kubernetes"
        case .doctor: "Doctor"
        }
    }

    var hasInspector: Bool {
        switch self {
        case .containers, .images, .volumes, .networks, .stacks, .kubernetes: true
        case .overview, .doctor: false
        }
    }
}

/// The section on screen, the stack in the editor, and the toolbar query every section filters by.
struct DashboardNavigation: Equatable {
    var selection: DashboardDestination = .overview {
        // The editor is part of Stacks. If it stays set, the next visit to Stacks opens it again.
        didSet { if selection != oldValue { openedStackID = nil } }
    }
    var searchText = ""
    var openedStackID: UUID?

    /// The stack editor needs the full width, and the inspector would only repeat its stack.
    var allowsInspector: Bool {
        selection.hasInspector && openedStackID == nil
    }

    /// For a jump from one section to another. A query typed for the old section could filter
    /// the new one down to nothing, and hide what the jump opened.
    mutating func open(_ destination: DashboardDestination) {
        selection = destination
        searchText = ""
    }
}

struct DashboardView: View {
    let model: RuntimeViewModel
    let resourceSettings: ContainerResourceSettings
    @State private var navigation = DashboardNavigation()
    @State private var resources = ResourceSelection()
    @Environment(\.openSettings) private var openSettings
    @State private var isConfirmingPrune = false
    @State private var isChoosingImageToRun = false
    @State private var showsContextLocation = false
    @State private var windowVisible = false
    @AppStorage(DashboardDestination.hiddenItemsKey) private var hiddenSidebarItems = ""
    /// Outlives the section's view, so a run in flight when the section is left is still the one
    /// a return visit joins (F-007), and the 30s window holds across visits (F-011).
    @State private var doctor: DoctorViewModel

    init(model: RuntimeViewModel, resourceSettings: ContainerResourceSettings) {
        self.model = model
        self.resourceSettings = resourceSettings
        _doctor = State(initialValue: DoctorViewModel(runtime: model))
    }

    var body: some View {
        NavigationSplitView {
            DashboardSidebar(selection: $navigation.selection, model: model)
                .navigationSplitViewColumnWidth(min: 196, ideal: 210, max: 248)
                .navigationTitle("")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    SidebarRuntimePanel(model: model)
                        .popover(isPresented: $showsContextLocation) {
                            Text("Open ⋯ at the bottom of the sidebar, then choose Use as Docker Context.")
                                .padding(16).frame(width: 260)
                        }
                }
                .columnChrome(separator: .trailing)
        } detail: {
            NavigationStack {
                Group {
                    switch navigation.selection {
                    case .overview:
                        OverviewView(
                            model: model, search: navigation.searchText, activate: openDashboardTarget,
                            reclaimSpace: { isConfirmingPrune = true })
                    case .containers:
                        ContainersView(
                            model: model,
                            searchText: navigation.searchText,
                            resources: $resources
                        )
                    case .images:
                        ImagesView(
                            model: model,
                            resourceSettings: resourceSettings,
                            searchText: navigation.searchText,
                            selectedImageID: $resources.imageID,
                            runImage: $resources.runImage
                        )
                    case .volumes:
                        VolumesView(
                            model: model,
                            searchText: navigation.searchText,
                            selectedVolumeName: $resources.volumeName
                        )
                    case .networks:
                        NetworksView(
                            model: model,
                            searchText: navigation.searchText,
                            selectedNetworkID: $resources.networkID
                        )
                    case .stacks:
                        StacksView(
                            model: model,
                            searchText: navigation.searchText,
                            selectedStackID: $resources.stackID,
                            openedStackID: $navigation.openedStackID
                        )
                    case .kubernetes:
                        KubernetesView(
                            model: model.clusters, searchText: navigation.searchText,
                            selection: $resources.clusterName
                        )
                    case .doctor:
                        DoctorView(doctor: doctor)
                    }
                }
                .fitsSplitColumn()
                .background { InspectorConstraintCollapse() }
                .navigationTitle(navigation.selection.title)
                .navigationSubtitle(headerSubtitle)
                .searchable(text: $navigation.searchText, placement: .toolbar, prompt: "Search")
                .toolbar {
                    ToolbarItem {
                        Button {
                            isChoosingImageToRun = true
                        } label: {
                            LucideLabel(title: "Run\u{2026}", icon: .play)
                        }
                        .help(
                            model.images.isEmpty
                                ? "Pull an image in Images first"
                                : "Run a container from a local image"
                        )
                        .disabled(
                            !model.canMutate || model.busyResource != nil || model.isRunningContainer
                                || model.images.isEmpty
                        )
                    }
                    ToolbarItem {
                        Menu {
                            Button("Reclaim Space") { isConfirmingPrune = true }
                                .disabled(!model.canMutate || model.busyResource != nil)
                            Button("Refresh") {
                                Task { await model.refreshFromRuntimeControls() }
                            }
                            .disabled(model.isLoading || model.isStarting)
                        } label: {
                            LucideLabel(title: "More", icon: .ellipsis)
                        }
                        // The indicator makes the menu wider than the round icon buttons next to it.
                        .menuIndicator(.hidden)
                        // The toolbar does not take the label's title and reads "chevron.pulldown" instead.
                        .accessibilityLabel("More")
                    }
                }
                .sheet(isPresented: $isChoosingImageToRun) {
                    RunContainerSheet(
                        images: model.images.map(\.displayName),
                        settings: resourceSettings
                    ) { image, limits in
                        Task { await model.run(image: image, resourceLimits: limits) }
                    }
                }
            }
            .columnChrome()
            .task(id: clusterPollKey) {
                if clusterPollKey != nil { await model.clusters.poll() }
            }
        }
        // Only on the split view does the inspector get its own part of the toolbar.
        .inspector(isPresented: inspectorPresented) {
            ResourceInspector(
                destination: navigation.selection,
                model: model,
                selection: $resources,
                openedStackID: $navigation.openedStackID
            )
            .columnChrome(separator: .leading)
            // A drag on the divider of a resizable inspector makes the split view loop and throw.
            .inspectorColumnWidth(404)
            .toolbar {
                if navigation.allowsInspector {
                    ToolbarItem {
                        Button {
                            resources.isInspectorShown.toggle()
                        } label: {
                            Label(
                                resources.isInspectorShown ? "Hide Inspector" : "Show Inspector",
                                systemImage: "sidebar.trailing"
                            )
                        }
                        .help(resources.isInspectorShown ? "Hide Inspector" : "Show Inspector")
                    }
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if !model.clusterRestartResult.isEmpty {
                ClusterRestartBanner(lines: model.clusterRestartResult) { model.clusterRestartResult = [] }
                    .padding(.leading, 10)
                    .padding(.bottom, 44)
            }
        }
        .background {
            DashboardWindowVisibility { windowVisible = $0 }
        }
        .onChange(of: dashboardVisible, initial: true) { _, visible in
            model.setResourceDashboardVisible(visible)
        }
        .onChange(of: navigation.selection) { _, selection in
            if selection != .kubernetes { resources.clusterNodeName = nil }
        }
        .modifier(ThemedToolbarBackground())
        .modifier(AppThemeInjector())
        .onChange(of: WelcomeSidebarNavigation.shared.destination, initial: true) { _, step in
            guard let step else { return }
            let destination = DashboardDestination.welcomeRoute(for: step) ?? .overview
            var hidden = DashboardDestination.hiddenItems(from: hiddenSidebarItems)
            hidden.remove(destination)
            hiddenSidebarItems = DashboardDestination.storedValue(hiding: hidden)
            navigation.open(destination)
            showsContextLocation = step == "socket"
            WelcomeSidebarNavigation.shared.destination = nil
        }
        .confirmationDialog(
            "Remove stopped containers and unused images?",
            isPresented: $isConfirmingPrune,
            titleVisibility: .visible
        ) {
            Button("Reclaim Space", role: .destructive) {
                Task { await model.pruneSystem() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Volumes are not touched. Remove unused volumes from the Volumes screen.")
        }
        .task {
            await model.refresh()
            model.loadStacks()
            await model.refreshStacks()
            await model.adoptDockerContextIfEnabled()
            model.startMonitoring()
            // Closed while this ran: `onDisappear` already cleared the flag.
            guard !Task.isCancelled else { return }
            model.isDashboardOpen = true
        }
        .onDisappear {
            model.isDashboardOpen = false
            model.setResourceDashboardVisible(false)
        }
        .sheet(isPresented: logsBinding) {
            ContainerLogsSheet(model: model)
        }
        .frame(minWidth: 1040, minHeight: 680)
    }

    private func openDashboardTarget(_ target: ResourceDashboardTarget) {
        let clusters = model.dashboardInventory.clusters ?? []
        let inventory = DashboardRouting.Inventory(
            containerIDs: Set(model.containers.map(\.id)),
            stackIDs: DashboardRouting.stackIDs(model.allStacks),
            clusterNodes: Dictionary(
                clusters.map { ($0.name, Set($0.nodes.map(\.name))) }, uniquingKeysWith: { first, _ in first }),
            networkIDs: Set(model.networks.map(\.id)), volumeNames: Set(model.volumes.map(\.name)))
        let route = DashboardRouting.resolve(target, inventory: inventory)
        var next = navigation
        var nextResources = resources
        let container = route.apply(navigation: &next, resources: &nextResources)
        if route.destination != nil {
            hiddenSidebarItems = route.revealingDestination(in: hiddenSidebarItems)
            model.selectedContainerID = container
        }
        navigation = next
        resources = nextResources
        if let pane = route.settingsPane { openSettings(pane: pane) }
        if route.unavailable { model.serviceMessage = "The selected item is no longer available." }
    }

    private var dashboardVisible: Bool {
        Self.resourceDashboardVisible(selection: navigation.selection, windowVisible: windowVisible)
    }

    private var clusterPollKey: Bool? {
        Self.clusterPollKey(
            selection: navigation.selection, windowVisible: windowVisible, reachable: model.clusterRuntimeReachable)
    }

    static func resourceDashboardVisible(selection: DashboardDestination, windowVisible: Bool) -> Bool {
        selection == .overview && windowVisible
    }

    static func clusterPollKey(selection: DashboardDestination, windowVisible: Bool, reachable: Bool) -> Bool? {
        switch selection {
        case .overview: resourceDashboardVisible(selection: selection, windowVisible: windowVisible) ? reachable : nil
        case .kubernetes: reachable
        default: nil
        }
    }

    private var headerSubtitle: String {
        switch navigation.selection {
        case .containers:
            let running = model.containers.filter(\.isRunning).count
            return "\(running) of \(model.containers.count) running"
        case .stacks:
            return "\(model.allStacks.count) stacks"
        case .kubernetes:
            return model.clusters.availability == .capable
                ? KubernetesCluster.countLabel(model.clusters.names.count) : ""
        case .images:
            return "\(model.images.count) images"
        case .volumes:
            return "\(model.volumes.count) volumes"
        case .networks:
            return "\(model.networks.count) networks"
        case .overview:
            return model.statusTitle
        case .doctor:
            return doctor.statusLine
        }
    }

    /// Where the inspector is not allowed, the column hides but the user's Hide or Show choice stays.
    private var inspectorPresented: Binding<Bool> {
        Self.inspectorPresented(navigation: $navigation, resources: $resources)
    }

    static func inspectorPresented(
        navigation: Binding<DashboardNavigation>, resources: Binding<ResourceSelection>
    ) -> Binding<Bool> {
        Binding(
            get: { navigation.wrappedValue.allowsInspector && resources.wrappedValue.isInspectorShown },
            set: { _ in }
        )
    }

    private var logsBinding: Binding<Bool> {
        Binding(
            get: { model.logs != nil },
            set: { isPresented in
                if !isPresented {
                    model.clearLogs()
                }
            }
        )
    }
}

private struct ContainerLogsSheet: View {
    let model: RuntimeViewModel

    var body: some View {
        OutputSheet(
            title: model.logsContainerName.map { "Logs · \($0)" } ?? "Logs",
            text: model.logs ?? "",
            close: model.clearLogs)
    }
}

private struct OutputSheet: View {
    let title: String
    let text: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                Text(text)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .defaultScrollAnchor(.bottom)
            .background(.black.opacity(0.88), in: .rect(cornerRadius: 10))
            .foregroundStyle(.white)
        }
        .padding(20)
        .frame(minWidth: 720, minHeight: 460)
    }
}

struct OverviewView: View {
    let model: RuntimeViewModel
    var search = ""
    var activate: (ResourceDashboardTarget) -> Void
    var reclaimSpace: (() -> Void)?
    @State private var presentedOutput: PresentedOutput?

    private struct PresentedOutput: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        let state = model.dashboardMetrics.presentation(
            runtime: model.runtimeState, inventoryError: model.dashboardInventoryWarning)
        ResourceDashboardView(
            state: state, search: search, activate: activate,
            reclaimSpace: model.busyResource == nil ? reclaimSpace : nil,
            startRuntime: model.dashboardStartRuntime, revealLog: { model.revealRuntimeLog() }, actionStrip: actionStrip
        )
        .sheet(item: $presentedOutput) { output in
            OutputSheet(title: "Run Output", text: output.text) { presentedOutput = nil }
        }
    }

    private var actionStrip: AnyView? {
        guard let result = model.overviewActionResult else { return nil }
        return AnyView(
            OverviewActionStrip(
                result: result,
                showOutput: { presentedOutput = PresentedOutput(text: $0) },
                dismiss: { model.dismissOverviewActionResult() }))
    }

}

struct OverviewActionStrip: View {
    let result: OverviewActionResult
    let showOutput: (String) -> Void
    let dismiss: () -> Void
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            LucideIcon(.info)
                .frame(width: 15, height: 15)
                .accessibilityHidden(true)
            Text(result.message)
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
                .help(result.message)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let output = result.output {
                Button("Show Output") { showOutput(output) }
                    .fixedSize()
            }
            if result.canDismiss {
                Button(action: dismiss) {
                    LucideIcon(.close).frame(width: 15, height: 15)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
            }
        }
        .foregroundStyle(theme.textPrimary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(theme.hairline)
                .allowsHitTesting(false)
        }
    }
}

extension RuntimeViewModel {
    var dashboardStartRuntime: (() -> Void)? {
        isHealthy || isStarting || isRestarting ? nil : { self.startRuntime() }
    }
}
