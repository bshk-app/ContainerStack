import SwiftUI

struct WelcomeView<Controls: View>: View {
    let session: WelcomeSession
    @ViewBuilder let controls: (WelcomeStep) -> Controls
    let openLocation: (WelcomeStep) -> Void
    let close: () -> Void
    var scrollOverflow: ((CGFloat) -> Void)?
    @Environment(\.colorScheme) private var scheme

    private var theme: AppTheme { .resolve(scheme) }
    private var newIDs: Set<String> { Set(session.policy.newSteps.map(\.id)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 216)
                Hairline(axis: .vertical)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Hairline()
            footer.frame(height: 51)
        }
        .frame(width: 780, height: 580)
        .background(theme.windowBackground)
        .foregroundStyle(theme.textPrimary)
        .environment(\.appTheme, theme)
        .navigationTitle(session.title)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Welcome to")
                    .font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                Text(
                    session.policy.mode == .first ? "ContainerStack" : "ContainerStack \(session.policy.currentVersion)"
                )
                .font(.system(size: 14, weight: .semibold))
            }
            .accessibilityElement(children: .combine)
            .padding(.horizontal, 10)
            .padding(.top, 30)
            VStack(spacing: 2) {
                ForEach(Array(session.policy.orderedSteps.enumerated()), id: \.element.id) { index, step in
                    stepButton(step, number: index + 1)
                }
            }
            Spacer(minLength: 12)
            Text("Open this again from Help › Welcome to ContainerStack.")
                .font(.system(size: 11)).foregroundStyle(theme.textTertiary)
                .padding(.horizontal, 10)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 22)
    }

    private func stepButton(_ step: WelcomeStep, number: Int) -> some View {
        Button {
            session.select(step.id)
        } label: {
            HStack(spacing: 8) {
                LucideIcon(step.icon)
                    .frame(width: 15, height: 15)
                    .foregroundStyle(session.selectedID == step.id ? theme.chartFill : theme.textSecondary)
                    .accessibilityHidden(true)
                Text(step.short).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
                if newIDs.contains(step.id) {
                    newBadge("New")
                } else if session.visited.contains(step.id), session.selectedID != step.id {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.textSecondary).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(session.selectedID == step.id ? theme.subtleFill : .clear, in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(number). \(step.short)\(newIDs.contains(step.id) ? ", New" : "")")
        .accessibilityAddTraits(session.selectedID == step.id ? .isSelected : [])
    }

    private var detail: some View {
        let step = session.selected
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(step.title).font(.system(size: 20, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if newIDs.contains(step.id) { newBadge("New in \(step.release)") }
                }
                Text(step.body)
                    .font(.system(size: 13)).foregroundStyle(theme.textSecondary)
                    .lineLimit(2, reservesSpace: true)
                    .accessibilityLabel(step.body)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 28)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    controls(step)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.cardBackground, in: .rect(cornerRadius: 10))
                        .clipShape(.rect(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline)
                                .allowsHitTesting(false)
                        }
                    Text(step.alternative)
                        .font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height - geometry.containerSize.height
            } action: { _, overflow in
                scrollOverflow?(overflow)
            }
            .id(step.id)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Where").foregroundStyle(theme.textSecondary)
                Text(step.location).fontWeight(.medium)
                Spacer(minLength: 0)
                Button(step.action) { openLocation(step) }
                    .buttonStyle(.bordered)
            }
            .font(.system(size: 12))
            .controlSize(.small)
            .padding(.vertical, 12)
        }
        .padding(.horizontal, 28)
    }

    private func newBadge(_ title: String) -> some View {
        Text(title).font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(Color(uiHex: scheme == .dark ? 0x64B5FF : 0x0060CC))
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(Color.accentColor.opacity(scheme == .dark ? 0.18 : 0.12), in: .rect(cornerRadius: 4))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Skip") { finish() }.buttonStyle(.plain).foregroundStyle(theme.textSecondary)
            Spacer()
            Text("\(session.index + 1) of \(session.policy.orderedSteps.count)")
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(theme.textTertiary)
            Button("Back") { session.select(session.policy.orderedSteps[session.index - 1].id) }
                .disabled(session.index == 0)
            Button(session.index == session.policy.orderedSteps.count - 1 ? "Done" : "Next") {
                if session.index == session.policy.orderedSteps.count - 1 {
                    finish()
                } else {
                    session.select(session.policy.orderedSteps[session.index + 1].id)
                }
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .controlSize(.small).padding(.horizontal, 20)
    }

    private func finish() {
        session.finish()
        close()
    }
}

struct WhatsNewView: View {
    let session: WelcomeSession
    let openStep: (String) -> Void
    @Environment(\.colorScheme) private var scheme

    private var theme: AppTheme { .resolve(scheme) }

    private var steps: [WelcomeStep] {
        session.policy.steps.filter {
            WelcomePolicy.compare($0.release, session.policy.currentVersion)
                == .orderedSame
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("What's New in ContainerStack \(session.policy.currentVersion)").font(.title2.weight(.semibold))
                ForEach(steps) { step in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(step.title).font(.headline)
                        Text(step.line).foregroundStyle(.secondary)
                        Button("Show in Welcome") { openStep(step.id) }.buttonStyle(.link)
                    }
                }
                Hairline()
                Text("Release notes").font(.headline)
                if WelcomeRelease.notes.isEmpty {
                    Text("No release notes are available for this version.").foregroundStyle(.secondary)
                } else {
                    ReleaseNotesContent(text: WelcomeRelease.notes)
                }
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 560, height: 500)
        .background(theme.windowBackground)
        .modifier(AppThemeInjector())
    }
}

private struct ReleaseNotesContent: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(text.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("### ") {
                    Text(String(line.dropFirst(4))).font(.headline).padding(.top, 4)
                } else if !line.isEmpty {
                    Text(.init(line.hasPrefix("* ") ? "• " + line.dropFirst(2) : line))
                        .font(.callout).textSelection(.enabled)
                }
            }
        }
    }
}
