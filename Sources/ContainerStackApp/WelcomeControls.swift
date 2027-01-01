import ContainerStackCore
import SwiftUI

struct WelcomeControls: View {
    let step: WelcomeStep
    let model: RuntimeViewModel
    let resources: ContainerResourceSettings
    let builder: ContainerResourceSettings
    let shared: SharedRuntimeSettings
    let commandLine: CommandLineSettings
    let skill: AgentSkillSettings
    let doctor: DoctorViewModel
    var initialRestartProblem: String?
    @AppStorage(BuilderIdleStop.minutesKey) private var idleMinutes = BuilderIdleStop.defaultMinutes

    var body: some View {
        Group {
            if step.id == "dashboard" {
                WelcomeDashboardBlock(readout: .init(model: model), startRuntime: model.dashboardStartRuntime)
            } else {
                let context = WelcomeDockerContextDisplay(active: model.activeDockerContext)
                VStack(spacing: 0) {
                    if step.id != "doctor" {
                        WelcomeFigure(step: step, resources: resources, context: context, idleMinutes: idleMinutes)
                        Hairline()
                    }
                    controlRows(context: context)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }

    private func controlRows(context: WelcomeDockerContextDisplay) -> some View {
        VStack(alignment: .leading, spacing: step.id == "shared" ? 6 : 8) {
            switch step.id {
            case "socket":
                Group {
                    LabeledContent("Context in use") {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(
                                    context == .unchecked
                                        ? Color.secondary : context.usesContainerStack ? .green : .orange
                                )
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text(context.name).monospaced()
                        }
                    }
                    Hairline()
                    LabeledContent("Socket") { Text("~/.containerstack/docker.sock").monospaced() }
                    LabeledContent("ContainerStack context") { Text("containerstack").monospaced() }
                    LabeledContent("Or set") {
                        Text("DOCKER_HOST=unix://$HOME/.containerstack/docker.sock").monospaced()
                    }
                }
                .labeledContentStyle(WelcomeControlRow())
            case "resources":
                resourceFields(resources)
                WelcomeBridgeRestart(
                    model: model, resources: resources, shared: shared, initialProblem: initialRestartProblem)
            case "builder":
                LabeledContent("Stop when idle for") {
                    Picker("Stop when idle for", selection: $idleMinutes) {
                        ForEach(BuilderIdleStop.choices, id: \.self) { minutes in
                            Text(minutes == 0 ? "Never" : "\(minutes) minutes").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .labeledContentStyle(WelcomeControlRow())
                resourceFields(builder)
                WelcomeBridgeRestart(model: model, resources: builder, shared: shared)
            case "cli":
                CommandLineAndAgentsView(commandLine: commandLine, agentSkill: skill)
            case "shared":
                SharedRuntimeSettingsSection(settings: shared, rowPadding: 6).controls
                    .disabled(shared.document == nil)
                if let problem = shared.problem ?? shared.bridgeProblem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                }
                WelcomeBridgeRestart(model: model, resources: resources, shared: shared)
            case "stacks":
                stackControls
            case "doctor":
                WelcomeDoctorControls(doctor: doctor)
            default:
                EmptyView()
            }
        }
    }

    private func resourceFields(_ settings: ContainerResourceSettings) -> some View {
        WelcomeResourceFields(settings: settings)
    }

    @ViewBuilder private var stackControls: some View {
        if let stack = model.allStacks.first {
            let services = model.stackStatuses[stack.id] ?? []
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(stack.name).fontWeight(.semibold)
                    Text("\(services.count) services, \(services.count(where: \.isRunning)) running")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack {
                    Button("Up") { Task { await model.upStack(stack) } }
                    Button("Down") { Task { await model.downStack(stack, removeVolumes: false) } }
                    Button("Restart") { Task { await model.restartStack(stack) } }
                }
                .disabled(!model.canMutate || model.busyStackID != nil)
            }
            Hairline()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 5) {
                ForEach(services, id: \.name) { service in
                    HStack(spacing: 6) {
                        Circle().fill(service.isRunning ? .green : .secondary).frame(width: 7, height: 7)
                        Text(service.name).lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityLabel("\(service.name), \(service.isRunning ? "Running" : "Stopped")")
                    .help(service.name)
                }
            }
            if let message = model.stackMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
        } else {
            Text("No stacks yet").fontWeight(.medium)
            Text("Add an existing compose file or create a stack from the sidebar.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct WelcomeControlRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content.multilineTextAlignment(.trailing)
        }
    }
}

private struct WelcomeBridgeRestart: View {
    let model: RuntimeViewModel
    let resources: ContainerResourceSettings
    let shared: SharedRuntimeSettings
    @State private var problem: String?

    init(
        model: RuntimeViewModel, resources: ContainerResourceSettings, shared: SharedRuntimeSettings,
        initialProblem: String? = nil
    ) {
        self.model = model
        self.resources = resources
        self.shared = shared
        _problem = State(initialValue: initialProblem)
    }

    var body: some View {
        if resources.awaitsBridgeRestart || shared.awaitsBridgeRestart {
            HStack(spacing: 12) {
                Text("Saved. Restart Docker Bridge to apply changes. Running containers keep their size.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Restart Docker Bridge") {
                    Task {
                        shared.beginBridgeRestart()
                        problem =
                            await model.restartBridge() ? nil : model.runtimeFailure ?? "Docker bridge restart failed."
                        resources.reload()
                        shared.reload()
                    }
                }
                .disabled(!model.canRestartRuntime || resources.problem != nil)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        }
    }
}

struct WelcomeDoctorControls: View {
    let doctor: DoctorViewModel
    private static let checks: [CheckID] = [.appRoot, .socket, .foreignBridge, .dockerContext]

    static func summary(_ report: DiagnosticReport) -> String {
        let results = checks.compactMap { report.check($0) }
        if results.count == checks.count, results.allSatisfy({ $0.verdict == .ok }) {
            return "All checks passed"
        }
        let repairs = results.count { $0.remedy != nil && ($0.verdict == .warning || $0.verdict == .failure) }
        if repairs == 0 { return "Checks incomplete" }
        return repairs == 1 ? "1 check needs a repair" : "\(repairs) checks need a repair"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
            if let failure = doctor.repairFailure {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
            if doctor.repairInProgress == nil {
                ForEach(Self.checks, id: \.self) { id in
                    Hairline()
                    checkRow(id)
                }
            }
        }
        .onAppear { doctor.appeared() }
        .onDisappear { doctor.disappeared() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            let report = doctor.isRunning || doctor.repairInProgress != nil ? nil : doctor.report
            Text(report.map(Self.summary) ?? doctor.statusLine).fontWeight(.semibold)
            Spacer(minLength: 0)
            if report != nil { Text(doctor.statusLine).font(.caption).foregroundStyle(.secondary) }
            Button("Check again") { doctor.checkAgain() }
                .disabled(doctor.isRunning || doctor.repairInProgress != nil)
        }
    }

    private func checkRow(_ id: CheckID) -> some View {
        let check = doctor.report?.check(id)
        return HStack {
            Circle().fill(check?.verdict.tint ?? .secondary).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                Text(id.title).fontWeight(.medium)
                Text(check?.summary ?? "Not checked yet").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let check, let action = DoctorAction(check.remedy) {
                Button(action.title) { Task { await doctor.perform(action) } }
                    .disabled(!doctor.canPerform(action))
            }
        }
        .padding(.vertical, 3)
    }
}
