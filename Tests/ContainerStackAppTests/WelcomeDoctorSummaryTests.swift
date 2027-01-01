import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct WelcomeDoctorSummaryTests {
    @Test func summaryAndRowsUseTheFullDoctorPassRule() {
        let healthy = CheckID.uiSet.map { id in
            check(id, verdict: id == .clusters ? .skipped : id == .sharedRuntimes ? .indeterminate : .ok)
        }
        let passing = report(healthy)
        #expect(WelcomeDoctorControls.summary(passing) == "All checks passed")
        #expect(WelcomeDoctorControls.checks(in: passing).count == 4)

        let routes = check(.routes, verdict: .failure, remedy: .restartRuntime)
        let failed = report(healthy.filter { $0.id != .routes } + [routes])
        #expect(WelcomeDoctorControls.summary(failed) == "1 check needs a repair")
        #expect(WelcomeDoctorControls.checks(in: failed).last == .routes)

        let incomplete = report(healthy.filter { $0.id != .routes })
        #expect(WelcomeDoctorControls.summary(incomplete) == "Checks incomplete")
        #expect(WelcomeDoctorControls.checks(in: incomplete).contains(.routes))
    }

    @Test func manualAdviceStaysVisibleWhenWelcomeOmitsTheDetail() {
        let advice = "Stop the other Docker bridge."
        let check = DiagnosticCheck(
            id: .foreignBridge, verdict: .warning, summary: "Another bridge holds the socket.",
            detail: advice, remedy: .manual(advice), duration: .zero)
        #expect(WelcomeDoctorControls.advice(for: check) == advice)
    }

    @Test func unrepairableWarningShowsAttentionAndItsDetail() {
        let detail = "The Kubernetes inventory could not be read."
        let cluster = DiagnosticCheck(
            id: .clusters, verdict: .warning, summary: "Clusters unavailable", detail: detail,
            remedy: nil, duration: .zero)
        let checks = CheckID.uiSet.filter { $0 != .clusters }.map { check($0) } + [cluster]
        #expect(WelcomeDoctorControls.summary(report(checks)) == "1 check needs attention")
        #expect(WelcomeDoctorControls.advice(for: cluster) == detail)

        let mixed = checks.filter { $0.id != .routes } + [check(.routes, verdict: .failure, remedy: .restartRuntime)]
        #expect(WelcomeDoctorControls.summary(report(mixed)) == "2 checks need attention")

        let indeterminate = DiagnosticCheck(
            id: .clusters, verdict: .indeterminate, summary: "Clusters unavailable", detail: detail,
            remedy: nil, duration: .zero)
        #expect(WelcomeDoctorControls.advice(for: indeterminate) == nil)
    }

    private func report(_ checks: [DiagnosticCheck]) -> DiagnosticReport {
        .init(checks: checks, ranAt: .distantPast)
    }

    private func check(_ id: CheckID, verdict: Verdict = .ok, remedy: Remedy? = nil) -> DiagnosticCheck {
        .init(id: id, verdict: verdict, summary: "", detail: nil, remedy: remedy, duration: .zero)
    }
}
