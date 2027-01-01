import ContainerStackCore
import SwiftUI

enum WelcomeDockerContextDisplay: Equatable {
    case unchecked
    case containerStack
    case other(String)

    init(active: String?) {
        switch active {
        case nil: self = .unchecked
        case DockerContext.name: self = .containerStack
        case let name?: self = .other(name)
        }
    }

    var name: String {
        switch self {
        case .unchecked: "Not checked yet"
        case .containerStack: DockerContext.name
        case .other(let name): name
        }
    }

    var usesContainerStack: Bool { self == .containerStack }
}

struct WelcomeFigure: View {
    let step: WelcomeStep
    var context = WelcomeDockerContextDisplay.unchecked
    var idleMinutes = BuilderIdleStop.defaultMinutes
    @Environment(\.appTheme) private var theme

    var body: some View {
        Group {
            switch step.id {
            case "socket": socket
            case "resources": resourceFigure
            case "builder": builderFigure
            case "stacks": stackFigure
            case "doctor": doctorFigure
            case "cli": commandFigure
            default: sharedFigure
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, minHeight: 116)
        .padding(14)
        .background(theme.windowBackground)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var socket: some View {
        HStack(spacing: 8) {
            tile("docker", detail: "docker compose", icon: .container)
            connector(active: context != .unchecked)
            tile("Docker context", detail: context.name, icon: .network)
            connector(active: context.usesContainerStack)
            VStack(spacing: 6) {
                endpoint("ContainerStack", active: context.usesContainerStack)
                endpoint(
                    "Other context",
                    active: context != .unchecked && !context.usesContainerStack)
            }
        }
    }

    private func endpoint(_ title: String, active: Bool) -> some View {
        Text(title)
            .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(active ? theme.chartFill.opacity(0.14) : theme.cardBackground, in: .rect(cornerRadius: 7))
    }

    private func connector(active: Bool = true) -> some View {
        LucideIcon(.arrowRight)
            .frame(width: 14, height: 14)
            .foregroundStyle(active ? theme.chartFill : theme.textTertiary)
    }

    private var resourceFigure: some View {
        HStack(spacing: 10) {
            tile("web", detail: "Default size", icon: .container)
            tile("api", detail: "Default size", icon: .container)
            tile("db · -m 1g", detail: "Own memory limit", icon: .container)
        }
    }

    private var builderFigure: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory that the builder holds").foregroundStyle(theme.textSecondary)
            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                Path { path in
                    path.move(to: CGPoint(x: 0, y: height))
                    path.addQuadCurve(
                        to: CGPoint(x: width * 0.3, y: 8),
                        control: CGPoint(x: width * 0.1, y: 8))
                    path.addLine(to: CGPoint(x: width * 0.65, y: 8))
                    if idleMinutes > 0 {
                        path.addLine(to: CGPoint(x: width * 0.65, y: height))
                        path.addLine(to: CGPoint(x: width * 0.79, y: height))
                        path.addQuadCurve(
                            to: CGPoint(x: width, y: 8),
                            control: CGPoint(x: width * 0.88, y: 8))
                    } else {
                        path.addLine(to: CGPoint(x: width, y: 8))
                    }
                }
                .stroke(theme.chartFill, lineWidth: 2)
            }
            .frame(height: 60)
            Hairline()
            HStack {
                Text("Build")
                Spacer()
                Text(idleMinutes == 0 ? "Idle · No automatic stop" : "Idle for \(idleMinutes) minutes")
                if idleMinutes > 0 {
                    Spacer()
                    Text("Stopped")
                    Spacer()
                    Text("Next build")
                }
            }
            .foregroundStyle(theme.textSecondary)
        }
    }

    private var stackFigure: some View {
        HStack(spacing: 12) {
            tile("compose.yaml", detail: "services: web, api, db", icon: .scrollText)
            connector()
            VStack(spacing: 6) {
                ForEach(["web", "api", "db"], id: \.self) { name in
                    HStack {
                        LucideIcon(.container).frame(width: 13, height: 13)
                        Text(name).monospaced()
                        Spacer()
                    }
                    .padding(7)
                    .background(theme.cardBackground, in: .rect(cornerRadius: 6))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var doctorFigure: some View {
        HStack(spacing: 8) {
            tile("Runtime storage", icon: .hardDrive)
            tile("Docker socket", icon: .network)
            tile("Docker bridge", icon: .container)
            tile("Docker context", icon: .layers)
        }
    }

    private var commandFigure: some View {
        HStack(spacing: 10) {
            tile("Terminal", detail: "$ cstack doctor", icon: .scrollText)
            tile("Codex or Claude Code", detail: "docker compose up -d db", icon: .sparkles)
        }
    }

    private var sharedFigure: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory of three MCP sessions, measured").foregroundStyle(theme.textSecondary)
            sharedBar("Three VMs", value: "1490 MB", fraction: 1, parts: 3)
            sharedBar("One shared VM", value: "560 MB", fraction: 560.0 / 1490, parts: 1)
        }
    }

    private func sharedBar(_ title: String, value: String, fraction: Double, parts: Int) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 108, alignment: .leading)
            GeometryReader { geometry in
                HStack(spacing: 3) {
                    ForEach(0..<parts, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(parts == 1 ? theme.chartFill : theme.textTertiary)
                    }
                }
                .frame(width: geometry.size.width * fraction)
            }
            .frame(height: 18)
            Text(value).monospacedDigit().frame(width: 63, alignment: .trailing)
        }
    }

    private func tile(_ title: String, detail: String? = nil, icon: Lucide) -> some View {
        VStack(spacing: 8) {
            LucideIcon(icon).frame(width: 20, height: 20).foregroundStyle(theme.chartFill)
            Text(title).fontWeight(.medium)
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(theme.textSecondary) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 82)
        .padding(.horizontal, 4)
        .background(theme.cardBackground, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline) }
    }
}

extension WelcomeStep {
    var icon: Lucide {
        switch id {
        case "socket": .network
        case "dashboard": .activity
        case "resources": .container
        case "builder": .package
        case "stacks": .layers
        case "doctor": .stethoscope
        case "cli": .scrollText
        default: .layers
        }
    }
}
