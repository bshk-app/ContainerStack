import ContainerStackCore
import SwiftUI

enum WelcomeDockerContextDisplay: Equatable {
    case unchecked
    case unknown
    case containerStack
    case other(String)

    init(active: String?, checked: Bool = false) {
        switch active {
        case nil: self = checked ? .unknown : .unchecked
        case DockerContext.name: self = .containerStack
        case let name?: self = .other(name)
        }
    }

    var name: String {
        switch self {
        case .unchecked: "Not checked yet"
        case .unknown: "Unknown"
        case .containerStack: DockerContext.name
        case .other(let name): name
        }
    }

    var usesContainerStack: Bool { self == .containerStack }
    var hasKnownSelection: Bool { self != .unchecked && self != .unknown }
}

struct WelcomeFigure: View {
    let step: WelcomeStep
    let resources: ContainerResourceSettings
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
            case "cli": commandFigure
            default:
                sharedFigure
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("1490 MB in three VMs, 560 MB in one shared VM")
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, minHeight: step.id == "shared" ? 76 : 116)
        .padding(14)
        .background(theme.windowBackground)
        .accessibilityHidden(step.id != "shared")
        .allowsHitTesting(false)
    }

    private var socket: some View {
        HStack(spacing: 0) {
            socketTile("docker", detail: "docker compose", active: true, command: true)
            Rectangle().fill(context.hasKnownSelection ? theme.chartFill : theme.textTertiary)
                .frame(width: 30, height: 2)
            socketTile("Docker context", detail: context.name, active: context.hasKnownSelection)
            contextBranches
            VStack(spacing: 18) {
                socketTile(
                    "ContainerStack", detail: contextDetail(for: .containerStack), active: context.usesContainerStack)
                socketTile(
                    "Other Docker context", detail: contextDetail(for: context, other: true),
                    active: context.hasKnownSelection && !context.usesContainerStack)
            }
        }
    }

    private func contextDetail(for selection: WelcomeDockerContextDisplay, other: Bool = false) -> String {
        if !context.hasKnownSelection { return context.name }
        let current = other ? !context.usesContainerStack : context == selection
        return current ? "Selected" : "Not selected"
    }

    private var contextBranches: some View {
        Canvas { canvas, size in
            for top in [true, false] {
                let active = context.hasKnownSelection && top == context.usesContainerStack
                let start = size.height / 2 + (top ? -7 : 7)
                let end = top ? 22.0 : size.height - 22
                let path = Path { line in
                    line.move(to: CGPoint(x: 0, y: start))
                    line.addCurve(
                        to: CGPoint(x: size.width, y: end),
                        control1: CGPoint(x: size.width / 2, y: start),
                        control2: CGPoint(x: size.width / 2, y: end))
                }
                canvas.stroke(
                    path, with: .color(active ? theme.chartFill : theme.textTertiary),
                    style: StrokeStyle(lineWidth: active ? 2 : 1.5, dash: active ? [] : [3, 4]))
            }
        }
        .frame(width: 40, height: 106)
    }

    private func socketTile(_ title: String, detail: String, active: Bool, command: Bool = false) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 12, design: command ? .monospaced : .default)).fontWeight(.medium)
            Text(detail).font(.system(size: 11, design: command ? .monospaced : .default))
                .foregroundStyle(theme.textSecondary)
        }
        .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(theme.cardBackground, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline) }
    }

    private func connector(active: Bool = true) -> some View {
        LucideIcon(.arrowRight)
            .frame(width: 14, height: 14)
            .foregroundStyle(active ? theme.chartFill : theme.textTertiary)
    }

    private var resourceFigure: some View {
        HStack(spacing: 10) {
            resourceTile("web", memory: "\(resources.memoryDescription), default")
            resourceTile("api", memory: "\(resources.memoryDescription), default")
            resourceTile("db  -m 1g", memory: "1 GiB, its own limit")
        }
    }

    private func resourceTile(_ name: String, memory: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("VM").foregroundStyle(theme.textSecondary)
            Text(name).monospaced()
                .frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(theme.chartFill.opacity(0.16), in: .rect(cornerRadius: 6))
            Text("\(resources.cpus) CPUs")
            Text(memory)
        }
        .padding(10)
        .background(theme.cardBackground, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline) }
    }

    private var builderFigure: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory that the builder holds").foregroundStyle(theme.textSecondary)
            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let line = Path { path in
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
                Path { fill in
                    fill.addPath(line)
                    fill.addLine(to: CGPoint(x: width, y: height))
                    fill.closeSubpath()
                }
                .fill(theme.chartFill.opacity(0.13))
                Path { borders in
                    for fraction in idleMinutes > 0 ? [0.3, 0.65, 0.79] : [0.3] {
                        let position = width * fraction
                        borders.move(to: CGPoint(x: position, y: 1))
                        borders.addLine(to: CGPoint(x: position, y: height))
                    }
                }
                .stroke(theme.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                line.stroke(theme.chartFill, lineWidth: 2)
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
            terminalTile("compose.yaml", lines: ["services:", "  web:", "    ports: [\"8080:80\"]", "  api:", "  db:"])
            connector()
            VStack(spacing: 6) {
                ForEach(["web", "api", "db"], id: \.self) { name in
                    HStack {
                        Circle().fill(theme.success).frame(width: 7, height: 7)
                        Text(name).monospaced()
                        Spacer()
                        if name == "web" { Text("8080 → 80").foregroundStyle(theme.textSecondary) }
                    }
                    .padding(7)
                    .background(theme.cardBackground, in: .rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.hairline) }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var commandFigure: some View {
        HStack(spacing: 10) {
            terminalTile(
                "Terminal",
                lines: [
                    "$ cstack doctor", "Docker bridge: ours", "Docker socket: healthy", "API version: 1.51",
                    "Engine: 28.5.2",
                ])
            terminalTile(
                "Codex or Claude Code",
                lines: [
                    "› Start the database", "docker compose up -d db", "runs in ContainerStack",
                ])
        }
    }

    private func terminalTile(_ title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundStyle(theme.textSecondary)
            Text(lines.joined(separator: "\n")).font(.system(size: 11, design: .monospaced))
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(theme.cardBackground, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(theme.hairline) }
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

}

extension WelcomeStep {
    var icon: Lucide {
        switch id {
        case "socket": .plug
        case "dashboard": .activity
        case "resources": .container
        case "builder": .package
        case "stacks": .layers
        case "doctor": .stethoscope
        case "cli": .terminal
        case "shared": .boxes
        default: .info
        }
    }
}
