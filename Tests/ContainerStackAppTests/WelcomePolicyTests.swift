import Foundation
import Testing

@testable import ContainerStackApp

struct WelcomePolicyTests {
    private let steps = WelcomeCatalog.steps

    @Test func checkedContextWithoutANameIsUnknown() {
        #expect(WelcomeDockerContextDisplay(active: nil, checked: false).name == "Not checked yet")
        let unknown = WelcomeDockerContextDisplay(active: nil, checked: true)
        #expect(unknown.name == "Unknown")
        #expect(!unknown.usesContainerStack)
    }

    @Test(arguments: [
        (nil as String?, "Not checked yet", false),
        ("containerstack", "containerstack", true),
        ("remote-dev", "remote-dev", false),
    ])
    func socketFigureUsesTheCheckedContext(active: String?, name: String, usesContainerStack: Bool) {
        let context = WelcomeDockerContextDisplay(active: active)
        #expect(context.name == name)
        #expect(context.usesContainerStack == usesContainerStack)
        #expect((context == .unchecked) == (active == nil))
    }

    private static let approvedCopy: [(String, String, String)] = [
        (
            "socket",
            "Select the containerstack context, and docker and docker compose use ContainerStack. The DOCKER_HOST "
                + "variable does the same for one terminal.",
            "Use as Docker Context is off by default. When you turn it on, ContainerStack creates and selects the "
                + "context. If you select another context later, ContainerStack keeps your choice. It does not replace "
                + "/var/run/docker.sock, so other Docker apps keep working."
        ),
        (
            "dashboard",
            "It opens when the app starts and shows the CPU and the memory that the VMs use, and the disk space "
                + "that ContainerStack uses.",
            "The Dashboard starts measurements only while it is on screen. The first CPU value shows after about "
                + "10 seconds."
        ),
        (
            "resources",
            "By default, Apple Container starts one VM per container. A container started with no CPU or memory limit "
                + "gets the default size.",
            "The default is all CPUs and a quarter of this Mac’s memory, minimum 2 GiB. Running containers keep "
                + "their size."
        ),
        (
            "builder",
            "A builder VM keeps the memory it has used until it stops. ContainerStack stops idle builders, and "
                + "the next build starts them again.",
            "Idle stop applies to the image builder and buildx. New sizes apply the next time the image builder starts."
        ),
        (
            "stacks",
            "Add a compose file you have, or make a new one. The stack editor changes ports and volumes and runs "
                + "Up, Down and Restart.",
            "Containers groups its list by stack. Down removes containers and managed networks. Named volumes stay."
        ),
        (
            "doctor",
            "Doctor checks the runtime, the Docker socket and bridge, and the Docker context. A failed check "
                + "shows its repair.",
            "The runtime status and its actions are at the bottom of the sidebar."
        ),
        (
            "cli",
            "cstack checks and controls ContainerStack from Terminal. The skill tells Codex and Claude Code to "
                + "use docker and cstack through ContainerStack.",
            "Install asks for an administrator password. The skill has its own copy of cstack, so agents work "
                + "without the command."
        ),
        (
            "shared",
            "Turn on a group, and each matching docker run -i --rm runs in one shared VM, not in a VM of its own.",
            "Sessions of one group share one container, so they are one trust domain. A run with a TTY, mounts, "
                + "ports or limits still gets its own VM."
        ),
    ]

    @Test(arguments: approvedCopy)
    func welcomeStepsUseApprovedLeadAndNote(id: String, lead: String, note: String) throws {
        let step = try #require(steps.first { $0.id == id })
        #expect(step.body == lead)
        #expect(step.alternative == note)
    }

    @Test(arguments: [
        ("dashboard", DashboardDestination.overview), ("doctor", .doctor), ("stacks", .stacks), ("socket", .overview),
    ])
    func welcomeSidebarStepsHaveExplicitRoutes(step: String, destination: DashboardDestination) {
        #expect(DashboardDestination.welcomeRoute(for: step) == destination)
    }

    @Test func dashboardReleaseOpensTheFullWelcomeWithDashboardFirst() {
        let policy = WelcomePolicy(currentVersion: "0.16.0", lastVersion: "0.15.0")
        #expect(policy.mode == .update)
        #expect(policy.newSteps.map(\.id) == ["dashboard"])
        #expect(policy.orderedSteps.first?.id == "dashboard")
        #expect(policy.orderedSteps.count == steps.count)
        #expect(WelcomePolicy(currentVersion: "0.16.0", lastVersion: "0.16.0").mode == nil)
        #expect(WelcomePolicy(currentVersion: "0.16.1", lastVersion: "0.16.0").mode == nil)
    }

    @MainActor @Test func dashboardUpdateSelectsTheNewStepInTheSession() throws {
        let suite = "WelcomeDashboardUpdate-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("0.15.0", forKey: WelcomeSession.lastVersionKey)
        let session = WelcomeSession(defaults: defaults, version: "0.16.0")
        #expect(session.policy.newSteps.map(\.id) == ["dashboard"])
        #expect(session.selected.id == "dashboard")
    }

    @Test func firstLaunchPlacesDashboardAfterSocketWithNoNewTag() {
        let policy = WelcomePolicy(currentVersion: "0.16.0", lastVersion: nil)
        #expect(policy.mode == .first)
        #expect(policy.newSteps.isEmpty)
        #expect(
            policy.orderedSteps.map(\.id) == [
                "socket", "dashboard", "resources", "builder", "stacks", "doctor", "cli", "shared",
            ])
    }

    @Test func settingsLocationsNameTheTargetPane() throws {
        let destinations: [(String, SettingsPane)] = [
            ("resources", .containers), ("builder", .imageBuilder),
            ("shared", .sharedRuntimes), ("cli", .codingAgents),
        ]
        for (id, pane) in destinations {
            let step = try #require(steps.first { $0.id == id })
            #expect(step.destination.settingsPane == pane)
        }
        for step in steps {
            if let pane = step.destination.settingsPane {
                #expect(step.location == "Settings › " + pane.title)
            }
        }
    }

    @Test func firstLaunchShowsAllStepsWithoutNewTags() {
        let policy = WelcomePolicy(currentVersion: "0.12.0", lastVersion: nil)
        #expect(policy.mode == .first)
        #expect(policy.newSteps.isEmpty)
        #expect(policy.orderedSteps.map(\.id) == WelcomeCatalog.steps.map(\.id))
    }

    @Test func minorReleaseWithNewStepsShowsUpdate() {
        let policy = WelcomePolicy(currentVersion: "0.12.0", lastVersion: "0.10.0", steps: steps)
        #expect(policy.mode == .update)
        #expect(policy.newSteps.map(\.id) == ["cli", "shared"])
        #expect(policy.orderedSteps.prefix(2).map(\.id) == ["cli", "shared"])
        #expect(policy.orderedSteps.count == WelcomeCatalog.steps.count)
    }

    @Test func minorReleaseWithoutNewStepsDoesNotShowWelcome() {
        #expect(WelcomeCatalog.steps.first { $0.id == "cli" }?.release == "0.12.0")
        let policy = WelcomePolicy(currentVersion: "0.12.1", lastVersion: "0.12.0")
        #expect(policy.mode == nil)
        #expect(policy.newSteps.isEmpty)
    }

    @Test func majorReleaseShowsWelcomeEvenWithoutNewSteps() {
        let policy = WelcomePolicy(currentVersion: "2.0.0", lastVersion: "1.9.0", steps: steps)
        #expect(policy.mode == .update)
        #expect(policy.newSteps.isEmpty)
    }

    @Test func sameVersionAndDowngradesDoNotShowWelcome() {
        #expect(WelcomePolicy(currentVersion: "0.12.0", lastVersion: "0.12.0").mode == nil)
        #expect(WelcomePolicy(currentVersion: "0.11.0", lastVersion: "0.12.0").mode == nil)
    }

    @Test func comparesVersionsNumericallyAndExcludesFutureSteps() {
        #expect(WelcomePolicy.compare("0.10.0", "0.9.0") == .orderedDescending)
        let policy = WelcomePolicy(currentVersion: "0.10.0", lastVersion: "0.9.0", steps: steps)
        #expect(!policy.newSteps.contains { $0.id == "shared" })
        #expect(policy.newSteps.isEmpty)
        #expect(WelcomeCatalog.steps.first { $0.id == "cli" }?.release == "0.12.0")
    }

    @MainActor @Test func skipRecordsSeenVersion() throws {
        let suite = "WelcomePolicyTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = WelcomeSession(defaults: defaults, version: "0.12.0")
        #expect(session.policy.mode == .first)
        session.select(session.selectedID)
        #expect(session.visited.isEmpty)
        session.finish()
        #expect(defaults.string(forKey: "lastWelcomeVersion") == "0.12.0")
        #expect(WelcomeSession(defaults: defaults, version: "0.12.0").policy.mode == nil)
        session.select("doctor")
        #expect(session.visited.contains("socket"))
        #expect(session.selected.id == "doctor")
    }

    @Test func extractsOnlyCurrentReleaseNotes() {
        let text = "## [0.12.0] - today\n\n### Features\n\nNew feature\n\n## [0.11.0]\nOld feature"
        #expect(WelcomeRelease.notes(version: "0.12.0", changelog: text) == "### Features\n\nNew feature")
        #expect(WelcomeRelease.notes(version: "0.9.0", changelog: text).isEmpty)
        #expect(WelcomeRelease.notes(version: "0.12.0", changelog: "").isEmpty)
    }

    @Test(arguments: [(" \n0.12.0\n", "0.12.0"), ("", ""), ("\n\t", "")])
    func readsVersionFromInjectedText(text: String, expected: String) {
        #expect(WelcomeRelease.version(from: text) == expected)
    }
}
