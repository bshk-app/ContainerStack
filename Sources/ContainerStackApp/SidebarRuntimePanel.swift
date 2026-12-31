import ContainerStackCore
import SwiftUI

/// Compact runtime footer. Full controls live in the overflow menu so the sidebar
/// can stay a single status line.
struct SidebarRuntimePanel: View {
    let model: RuntimeViewModel
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(theme.hairline)
                .frame(height: 0.5)
            HStack(spacing: 8) {
                indicator
                Text(footerLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(footerColor)
                    .lineLimit(1)
                    .help(footerHelp)
                Spacer(minLength: 0)
                if model.runtimeState.isDegraded || model.runtimeUpdateMessage != nil {
                    Button("Restart") {
                        Task { await model.restartRuntime(replacingSibling: true) }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canRestartRuntime)
                } else if !model.isHealthy {
                    Button("Start") {
                        model.startRuntime()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.runtimeState == .starting || model.isRestarting)
                }
                runtimeMenu
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
        }
    }

    private var footerLabel: String {
        if model.isRestarting, let message = model.runtimeMessage, message.hasPrefix("Stopping cluster ") {
            return message
        }
        if let serviceMessage = model.serviceMessage, !serviceMessage.isEmpty {
            return serviceMessage
        }
        if model.runtimeUpdateMessage != nil { return "Update ready" }
        switch model.runtimeState {
        case .running:
            return "Engine running · \(RuntimeProcessConfiguration.pinnedContainerVersion)"
        case .starting:
            return "Starting…"
        default:
            return model.statusTitle
        }
    }

    private var footerColor: Color {
        if let serviceMessage = model.serviceMessage,
            serviceMessage.localizedCaseInsensitiveContains("fail")
        {
            return .orange
        }
        if model.serviceMessage != nil {
            return theme.textPrimary
        }
        if model.conflictingDockerContext != nil || model.dockerContextEnvironmentConflict != nil {
            return .orange
        }
        return theme.textSecondary
    }

    private var footerHelp: String {
        var parts: [String] = []
        if let serviceMessage = model.serviceMessage {
            parts.append(serviceMessage)
        }
        if let update = model.runtimeUpdateMessage { parts.append(update) }
        parts.append(model.socketPath)
        if let detail = model.statusDetail ?? unhealthyMessage {
            parts.append(detail)
        }
        if let context = model.activeDockerContext {
            parts.append("Docker context: \(context)")
        }
        parts.append("LaunchAgent: \(model.launchAgentStatus)")
        return parts.joined(separator: "\n")
    }

    private var runtimeMenu: some View {
        Menu {
            Button("Refresh Now") {
                Task { await model.refreshFromRuntimeControls() }
            }
            Button("Restart Runtime") {
                Task { await model.restartRuntime(replacingSibling: true) }
            }
            .disabled(!model.canRestartRuntime)
            Button("Stop Runtime") {
                Task { await model.stopRuntime(replacingSibling: true) }
            }
            // Enabled while a Start or Restart runs: the user's last instruction wins (#102).
            .disabled(model.isStopping)
            .help("Stops the Docker bridge. Kubernetes clusters keep running.")
            Divider()
            Toggle("Use as Docker Context", isOn: dockerContextBinding)
            if model.conflictingDockerContext != nil
                && model.dockerContextEnvironmentConflict == nil
            {
                Button("Use ContainerStack Context") {
                    Task { await model.useDockerContext() }
                }
            }
            Button("Reveal Runtime Log") {
                model.revealRuntimeLog()
            }
            Divider()
            Button("Enable at Login") {
                model.registerRuntime()
            }
            Button("Disable at Login") {
                model.unregisterRuntime()
            }
        } label: {
            LucideIcon(.ellipsis)
                .frame(width: 12, height: 12)
                .foregroundStyle(theme.textSecondary)
                .frame(width: 20, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Runtime actions")
        .accessibilityLabel("Runtime actions")
    }

    private var unhealthyMessage: String? {
        model.isHealthy ? nil : model.runtimeMessage
    }

    private var dockerContextBinding: Binding<Bool> {
        Binding(
            get: { model.takesOverDockerContext },
            set: { model.takesOverDockerContext = $0 }
        )
    }

    @ViewBuilder
    private var indicator: some View {
        switch model.runtimeState {
        case .starting:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 10, height: 10)
        case .running:
            Circle().fill(model.runtimeUpdateMessage == nil ? Color.green : .yellow).frame(width: 8, height: 8)
        case .degraded, .detached, .foreignBridge:
            Circle().fill(.yellow).frame(width: 8, height: 8)
        case .offline:
            Circle().fill(.orange).frame(width: 8, height: 8)
        case .unknown:
            Circle().fill(.secondary).frame(width: 8, height: 8)
        }
    }
}

struct ClusterRestartBanner: View {
    let lines: [String]
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ViewThatFits(in: .vertical) {
                message
                ScrollView { message }
            }
            .frame(maxHeight: 128)
            Button("Dismiss cluster restart result", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(8)
        .frame(width: 176)
        .background(.regularMaterial, in: .rect(cornerRadius: 6))
    }

    private var message: some View {
        Text(lines.joined(separator: "\n"))
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
