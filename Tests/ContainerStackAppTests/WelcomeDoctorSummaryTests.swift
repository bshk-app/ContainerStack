import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct WelcomeDoctorSummaryTests {
    @Test func summaryCountsOnlyTheFourVisibleChecks() {
        let healthy = [CheckID.appRoot, .socket, .foreignBridge, .dockerContext].map { check($0) }
        #expect(
            summary(healthy + [check(.versions, verdict: .failure, remedy: .restartRuntime)]) == "All checks passed")
        #expect(summary(Array(healthy.dropLast())) == "Checks incomplete")
        #expect(
            summary(Array(healthy.dropLast()) + [check(.dockerContext, verdict: .indeterminate)]) == "Checks incomplete"
        )
        #expect(
            summary(
                Array(healthy.dropLast()) + [check(.dockerContext, verdict: .warning, remedy: .repairDockerContext)])
                == "1 check needs a repair")
        #expect(
            summary([
                check(.appRoot), check(.foreignBridge),
                check(.socket, verdict: .failure, remedy: .restartRuntime),
                check(.dockerContext, verdict: .warning, remedy: .repairDockerContext),
            ]) == "2 checks need a repair")
    }

    private func summary(_ checks: [DiagnosticCheck]) -> String {
        WelcomeDoctorControls.summary(.init(checks: checks, ranAt: .distantPast))
    }

    private func check(_ id: CheckID, verdict: Verdict = .ok, remedy: Remedy? = nil) -> DiagnosticCheck {
        .init(id: id, verdict: verdict, summary: "", detail: nil, remedy: remedy, duration: .zero)
    }
}
