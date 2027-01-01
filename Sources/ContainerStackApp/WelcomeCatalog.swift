import Foundation

enum WelcomeDestination: Equatable {
    case settings(SettingsPane)
    case sidebar(String)

    var title: String {
        switch self {
        case .settings(let pane): "Settings › " + pane.title
        case .sidebar(let text): text
        }
    }

    var settingsPane: SettingsPane? {
        if case .settings(let pane) = self { return pane }
        return nil
    }
}

struct WelcomeStep: Identifiable, Equatable {
    let id: String
    let short: String
    let release: String
    let title: String
    let body: String
    let line: String
    let destination: WelcomeDestination
    let action: String
    let alternative: String

    var location: String { destination.title }
}

enum WelcomeCatalog {
    private static let existingSteps: [WelcomeStep] = [
        WelcomeStep(
            id: "socket",
            short: "Docker context",
            release: "0.1",
            title: "Use the Docker context",
            body:
                "Select the containerstack context, and docker and docker compose use ContainerStack. The DOCKER_HOST "
                + "variable does the same for one terminal.",
            line: "Use the containerstack context or set DOCKER_HOST to reach ContainerStack.",
            destination: .sidebar("Sidebar › ⋯ at the bottom › Use as Docker Context"),
            action: "Show in Sidebar",
            alternative:
                "Use as Docker Context is off by default. When you turn it on, ContainerStack creates and selects the "
                + "context. If you select another context later, ContainerStack keeps your choice. It does not replace "
                + "/var/run/docker.sock, so other Docker apps keep working."),
        WelcomeStep(
            id: "dashboard",
            short: "Dashboard",
            release: "0.16.0",
            title: "Dashboard shows the resources in use",
            body:
                "It opens when the app starts and shows the CPU and the memory that the VMs use, and the disk space that "
                + "ContainerStack uses.",
            line: "See the CPU, memory and disk space in use, and which items use them.",
            destination: .sidebar("Sidebar › Dashboard"),
            action: "Show in Sidebar",
            alternative:
                "The Dashboard starts measurements only while it is on screen. The first CPU value shows after about 10 "
                + "seconds."),
        WelcomeStep(
            id: "resources",
            short: "Container size",
            release: "0.9.0",
            title: "Each container is a virtual machine",
            body:
                "By default, Apple Container starts one VM per container. A container started with no CPU or memory limit "
                + "gets the default size.",
            line: "Each container is a VM. Set the size of containers with no limit.",
            destination: .settings(.containers),
            action: "Open Settings",
            alternative:
                "The default is all CPUs and a quarter of this Mac’s memory, minimum 2 GiB. Running containers keep their "
                + "size."),
        WelcomeStep(
            id: "builder",
            short: "Image builder",
            release: "0.9.0",
            title: "Builders stop when idle",
            body:
                "A builder VM keeps the memory it has used until it stops. ContainerStack stops idle builders, and the "
                + "next build starts them again.",
            line: "A builder keeps its memory until it stops. Set when to stop idle builders.",
            destination: .settings(.imageBuilder),
            action: "Open Settings",
            alternative:
                "Idle stop applies to the image builder and buildx. New sizes apply the next time the image builder "
                + "starts."),
        WelcomeStep(
            id: "stacks",
            short: "Stacks",
            release: "0.1",
            title: "Compose files become stacks",
            body:
                "Add a compose file you have, or make a new one. The stack editor changes ports and volumes and runs Up, "
                + "Down and Restart.",
            line: "Register compose files, edit ports and volumes, run Up and Down.",
            destination: .sidebar("Sidebar › Stacks › Add Existing… or New Stack…"),
            action: "Show in Sidebar",
            alternative:
                "Containers groups its list by stack. Down removes containers and managed networks. Named volumes stay."
        ),
        WelcomeStep(
            id: "doctor",
            short: "Doctor",
            release: "0.1",
            title: "Doctor checks the setup and repairs it",
            body:
                "Doctor checks the runtime, the Docker socket and bridge, and the Docker context. A failed check shows "
                + "its repair.",
            line: "Checks the socket, the bridge and the context, and repairs them.",
            destination: .sidebar("Sidebar › Doctor"),
            action: "Show in Sidebar",
            alternative: "The runtime status and its actions are at the bottom of the sidebar."),
    ]

    static let steps: [WelcomeStep] =
        existingSteps + [
            WelcomeStep(
                id: "cli",
                short: "Command line",
                release: "0.12.0",
                title: "Command line and coding agents",
                body:
                    "cstack checks and controls ContainerStack from Terminal. The skill tells Codex and Claude Code to use "
                    + "docker and cstack through ContainerStack.",
                line: "Install the cstack command. Let Codex and Claude Code use ContainerStack.",
                destination: .settings(.codingAgents),
                action: "Open Settings",
                alternative:
                    "Install asks for an administrator password. The skill has its own copy of cstack, so agents work without "
                    + "the command."),
            WelcomeStep(
                id: "shared",
                short: "Shared runtimes",
                release: "0.11.0",
                title: "MCP sessions can share one VM",
                body:
                    "Turn on a group, and each matching docker run -i --rm runs in one shared VM, not in a VM of its own.",
                line: "Several MCP sessions share one VM: about 560 MB for three, not 1490 MB.",
                destination: .settings(.sharedRuntimes),
                action: "Open Settings",
                alternative:
                    "Sessions of one group share one container, so they are one trust domain. A run with a TTY, mounts, ports "
                    + "or limits still gets its own VM."),
        ]
}
