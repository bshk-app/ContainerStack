import ContainerStackCore
import Testing

@testable import ContainerStackApp

@Suite("Bridge adoption")
@MainActor
struct BridgeAdoptionTests {
    private let shipped = RuntimeHelperIdentity(bundleVersion: "1.0", digest: "aaaa111122223333")
    private let older = RuntimeHelperIdentity(bundleVersion: "0.9", digest: "bbbb222233334444")

    @Test func switchingFromHomebrewWaitsForAnExplicitRestart() async {
        let model = RuntimeViewModel()
        let config = RuntimeProcessConfiguration(
            containerPath: "/app/bin/container", socktainerPath: "/app/socktainer", containerInstallRoot: "/app")
        model.steps.systemStatus = { _ in "" }
        #expect(await model.deferBundledUpdate(config, adoptingBridge: true))
        #expect(await model.deferBundledUpdate(config))
        model.steps.systemStatus = { _ in "status running\nserver.version 1.7.1\npaths.installRoot /opt/homebrew" }
        #expect(await model.deferBundledUpdate(config))
        #expect(model.runtimeUpdateMessage?.contains("1.7.1") == true)
        model.steps.clusterPreflight = { _, _ in .empty }
        model.steps.confirmClusterRestart = { warning in
            #expect(warning.contains("--rm"))
            return false
        }
        #expect(await model.confirmRuntimeRestart() == nil)
        model.steps.systemStatus = { _ in
            "status running\nserver.version 1.8.0\npaths.installRoot /app/\nclient.commit abc\nserver.commit abc"
        }
        #expect(await model.deferBundledUpdate(config) == false)
        #expect(model.runtimeUpdateMessage == nil)
    }

    @Test("An answering socket with no named holder is reported as foreign")
    func unnamedHolderIsReportedAsForeign() async {
        let model = RuntimeViewModel()
        model.applyState(socketResponds: true)
        var restarted = false

        await model.adoptBridgeIfStale(
            recorded: older,
            current: shipped,
            restart: {
                restarted = true
                return .completed(false)
            },
            recordIdentity: {},
            foreignBridge: { await model.currentForeignBridge() }
        )

        #expect(model.serviceMessage == RuntimeState.foreignBridge(ForeignBridge(socketPath: model.socketPath)).detail)
        #expect(!restarted)
    }

    @Test("Start retries an ownership check whose probe restart was dropped")
    func startRetriesDroppedProbeCheck() async {
        let model = RuntimeViewModel()
        let gates = StepGates()
        let turn = model.admit(.start, origin: .user)
        guard case .run(let token) = turn else {
            Issue.record("Start was not admitted")
            return
        }
        defer { _ = model.lifecycle.finish(token) }
        let observed = model.lifecycle.generation
        model.applyState(socketResponds: true)
        await gates.hold("probe ownership")
        var probeRestartWasDropped = false
        let probe = Task {
            await model.adoptBridgeIfStale(
                recorded: older,
                current: shipped,
                restart: {
                    let outcome = await model.run(
                        .restart(replacingSibling: false), origin: .staleBridge,
                        observed: observed)
                    #expect(outcome == .dropped)
                    probeRestartWasDropped = outcome == .dropped
                    return outcome
                },
                recordIdentity: { Issue.record("The dropped restart recorded an identity") },
                foreignBridge: {
                    await gates.pass("probe ownership")
                    return nil
                }
            )
            return true
        }
        await gates.waitUntilEntered("probe ownership", within: .seconds(5))

        // The release cannot run on MainActor until Start enters the check below.
        let release = Task { @MainActor in await gates.release("probe ownership") }
        var startRestarts = 0
        await model.adoptBridgeIfStale(
            recorded: older,
            current: shipped,
            restart: {
                #expect(probeRestartWasDropped)
                #expect(model.lifecycle.isCurrent(token))
                startRestarts += 1
                return .completed(true)
            },
            recordIdentity: {}
        )
        await release.value
        #expect(await settled(probe, within: .seconds(5)) == true)
        #expect(startRestarts == 1)
    }
}
