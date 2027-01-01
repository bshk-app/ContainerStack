import ContainerStackCore
import SwiftUI

struct WelcomeStackSelection {
    private var captured: ComposeStack?

    mutating func capture(_ stack: ComposeStack?) {
        if captured == nil { captured = stack }
    }

    func displayed(in stacks: [ComposeStack]) -> ComposeStack? { active(in: stacks) ?? captured }

    func active(in stacks: [ComposeStack]) -> ComposeStack? {
        guard let captured else { return nil }
        return stacks.first { $0.id == captured.id }
    }
}

struct WelcomeStackServices {
    struct Service: Identifiable {
        let name: String
        let isRunning: Bool
        var id: String { name }
    }

    let services: [Service]

    init(_ statuses: [ComposeServiceStatus]?) {
        let statuses = statuses ?? []
        let runningNames = Set(statuses.lazy.filter(\.isRunning).map(\.name))
        var seen: Set<String> = []
        services = statuses.compactMap { service in
            guard seen.insert(service.name).inserted else { return nil }
            return Service(name: service.name, isRunning: runningNames.contains(service.name))
        }
    }

    var summary: String {
        if services.isEmpty { return "Not inspected" }
        let count = services.count
        return "\(count) \(count == 1 ? "service" : "services"), \(services.count(where: \.isRunning)) running"
    }
}

struct WelcomeStackControls: View {
    let model: RuntimeViewModel
    @State private var selection: WelcomeStackSelection
    @Environment(\.appTheme) private var theme

    init(model: RuntimeViewModel) {
        self.model = model
        var initial = WelcomeStackSelection()
        initial.capture(model.allStacks.first)
        _selection = State(initialValue: initial)
    }

    private var active: ComposeStack? { selection.active(in: model.allStacks) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let stack = selection.displayed(in: model.allStacks) {
                let readout = WelcomeStackServices(active.flatMap { model.stackStatuses[$0.id] })
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stack.name).fontWeight(.semibold)
                        Text(readout.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    buttons
                }
                if !readout.services.isEmpty {
                    Hairline()
                    serviceGrid(readout.services)
                }
                if let message = model.stackMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("No stacks yet").fontWeight(.medium)
                Text("Add an existing compose file or create a stack from the sidebar.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            selection = WelcomeStackSelection()
            selection.capture(model.allStacks.first)
        }
        .onChange(of: model.allStacks.first) { _, first in selection.capture(first) }
    }

    private var buttons: some View {
        HStack {
            Button("Up") { perform { await model.upStack($0) } }
            Button("Down") { perform { await model.downStack($0, removeVolumes: false) } }
            Button("Restart") { perform { await model.restartStack($0) } }
        }
        .disabled(active == nil || !model.canMutate || model.busyStackID != nil)
    }

    private func perform(_ action: @escaping @MainActor (ComposeStack) async -> Void) {
        Task {
            guard let active, model.canMutate, model.busyStackID == nil else { return }
            await action(active)
        }
    }

    private func serviceGrid(_ services: [WelcomeStackServices.Service]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 5) {
            ForEach(services) { service in
                HStack(spacing: 6) {
                    Circle().fill(service.isRunning ? theme.success : theme.textSecondary).frame(width: 7, height: 7)
                    Text(service.name).lineLimit(1).truncationMode(.middle)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(service.name), \(service.isRunning ? "Running" : "Stopped")")
                .help(service.name)
            }
        }
    }
}
