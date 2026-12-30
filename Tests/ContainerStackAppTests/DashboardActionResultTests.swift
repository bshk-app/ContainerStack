import ContainerStackCore
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardActionResultTests {
    private static let image = "alpine:3.22"
    private static let result = "alpine:3.22 exited with status 0."
    private static let limits = ContainerResourceLimits(cpus: 1, memoryInBytes: 512 * 1_024 * 1_024)

    @Test(arguments: [false, true])
    func repeatedWritesChooseTheNewestNonemptyMessage(containerFirst: Bool) {
        let model = makeModel()
        #expect(model.overviewActionResult == nil)

        if containerFirst {
            model.containerMessage = "Container"
            model.resourceMessage = "Resource"
            #expect(model.overviewActionResult?.message == "Resource")
            model.containerMessage = "Container"
            #expect(model.overviewActionResult?.message == "Container")
            model.containerMessage = ""
            #expect(model.overviewActionResult?.message == "Resource")
        } else {
            model.resourceMessage = "Resource"
            model.containerMessage = "Container"
            #expect(model.overviewActionResult?.message == "Container")
            model.resourceMessage = "Resource"
            #expect(model.overviewActionResult?.message == "Resource")
            model.resourceMessage = ""
            #expect(model.overviewActionResult?.message == "Container")
        }
    }

    @Test(arguments: ["hello", ""])
    func outputBelongsOnlyToTheCurrentRunResult(output: String) async {
        let model = makeModel(output: output)
        await model.run(image: Self.image, resourceLimits: Self.limits)

        #expect(model.overviewActionResult?.message == Self.result)
        #expect(model.containerOutput == output)
        #expect(model.overviewActionResult?.output == (output.isEmpty ? nil : output))

        model.resourceMessage = Self.result
        #expect(model.overviewActionResult?.output == nil)
        #expect(model.containerOutput == output)
        model.resourceMessage = ""
        #expect(model.overviewActionResult?.output == (output.isEmpty ? nil : output))
        model.containerMessage = Self.result
        #expect(model.overviewActionResult?.output == nil)
        #expect(model.containerOutput == output)
    }

    @Test func runClearsPreviousOutputBeforeItSuspendsAndPublishesItsOwnResult() async {
        let transport = makeTransport(holding: ["/containers/run/wait"])
        let model = makeModel(transport: transport)
        model.containerOutput = "previous"
        let run = Task { await model.run(image: Self.image, resourceLimits: Self.limits) }
        await transport.waitUntilRequested("/containers/run/wait")

        #expect(model.overviewActionResult?.message == "Running alpine:3.22…")
        #expect(model.overviewActionResult?.output == nil)
        #expect(model.containerOutput == nil)
        model.resourceMessage = "Reclaimed space."
        #expect(model.overviewActionResult?.message == "Reclaimed space.")
        await transport.release("/containers/run/wait")
        await run.value

        #expect(model.overviewActionResult?.message == Self.result)
        #expect(model.overviewActionResult?.output == "hello")
    }

    @Test func dismissClearsBothResultsAndTheOutput() async {
        let model = makeModel()
        await model.run(image: Self.image, resourceLimits: Self.limits)
        model.resourceMessage = "Reclaimed space."
        #expect(model.overviewActionResult?.canDismiss == true)

        model.dismissOverviewActionResult()

        #expect(model.containerMessage == nil)
        #expect(model.resourceMessage == nil)
        #expect(model.containerOutput == nil)
        #expect(model.overviewActionResult == nil)
    }

    @Test(arguments: [false, true])
    func dismissPreservesTheCheckingMessageUntilRecovery(containerIsChecking: Bool) async {
        let model = makeModel()
        await model.run(image: Self.image, resourceLimits: Self.limits)
        let checking = RuntimeViewModel.checkingRuntimeMessage
        if containerIsChecking {
            model.containerMessage = checking
            model.resourceMessage = "Reclaimed space."
        } else {
            model.resourceMessage = checking
            model.containerMessage = "Stopped web."
        }

        model.dismissOverviewActionResult()

        #expect(model.containerMessage == (containerIsChecking ? checking : nil))
        #expect(model.resourceMessage == (containerIsChecking ? nil : checking))
        #expect(model.containerOutput == nil)
        #expect(model.overviewActionResult?.message == checking)
        #expect(model.overviewActionResult?.canDismiss == false)

        model.settleFinishedRuntimeCheck()
        let recovered =
            containerIsChecking
            ? "Container stop timed out; runtime remains available."
            : "Stop timed out; runtime remains available."
        #expect(model.overviewActionResult?.message == recovered)
        #expect(model.overviewActionResult?.canDismiss == true)
        #expect(model.overviewActionResult?.output == nil)
    }

    @Test func recoveryReplacementIsANewWrite() {
        let model = makeModel()
        model.containerMessage = RuntimeViewModel.checkingRuntimeMessage
        model.resourceMessage = "Reclaimed space."

        model.settleFinishedRuntimeCheck()

        #expect(model.overviewActionResult?.message == "Container stop timed out; runtime remains available.")
    }

    private func makeModel(output: String = "hello", transport: GatedDockerTransport? = nil) -> RuntimeViewModel {
        let model = RuntimeViewModel(client: DockerAPIClient(transport: transport ?? makeTransport(output: output)))
        model.applyState(socketResponds: true)
        return model
    }

    private func makeTransport(output: String = "hello", holding: Set<String> = []) -> GatedDockerTransport {
        GatedDockerTransport(
            answers: [
                "/containers/create": #"{"Id":"run"}"#, "/containers/run/start": "",
                "/containers/run/wait": #"{"StatusCode":0}"#, "/containers/run/logs": output,
                "/containers/run": "", "/containers/json": "[]",
            ],
            holding: holding)
    }
}
