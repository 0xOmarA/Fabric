internal import AppKit
internal import FabricComponents
internal import FabricPresentation
package import FabricPlatform
internal import FabricStrings
internal import Foundation
package import SwiftUI

extension SettingsPaneViews {
    package static func softwareUpdates(_ updates: UpdateCoordinator?, open: @escaping (URL) -> Void) -> AnyView {
        AnyView(SoftwareUpdatesPane(updates: updates, open: open))
    }
}

struct SoftwareUpdatesPane: View {
    let updates: UpdateCoordinator?
    let open: (URL) -> Void
    @State private var snapshot = UpdateSnapshot()
    @State private var confirmInstall = false
    @State private var notesVisible = false
    @State private var actionProblem: UpdateProblem?
    @State private var tasks = ModelTasks()
    @Environment(\.fabricContrast) private var contrast

    var body: some View {
        let mayCheck = snapshot.canCheck && !snapshot.managed
        let mayInstall = mayCheck && snapshot.canInstall && snapshot.preferences.checks
        VStack(alignment: .leading, spacing: 16) {
            card {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 42, height: 42)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        PrefsText(identity.name, role: .prefsSectionTitle, colour: .fixed(.bodyText))
                        detail(identity.version).textSelection(.enabled)
                    }
                }
                status
                if let last = snapshot.lastSuccess {
                    detail(L10n.updatesLastCheck(date: date(last)))
                } else if snapshot.status != .firstCheck || !snapshot.preferences.checks {
                    detail(L10n.updatesNeverChecked())
                }
                if let actionProblem { detail(problemText(actionProblem)) }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }
                    VStack(alignment: .leading, spacing: 8) { actions }
                }
                if notesVisible, let offer = snapshot.offer {
                    detail(offer.notes).textSelection(.enabled)
                }
            }
            PrefsSection(L10n.updatesAutomatic()) {
                card {
                    switchRow(L10n.updatesChecks(), help: L10n.updatesChecksHelp(),
                              value: mayCheck && snapshot.preferences.checks, disabled: !mayCheck) { value in
                        perform { try await $0.setChecks(value) }
                    }
                    Divider()
                    switchRow(
                        L10n.updatesInstalls(),
                        help: installHelp,
                        value: mayInstall && snapshot.preferences.installs,
                        disabled: !mayInstall
                    ) { value in
                        perform { try await $0.setInstalls(value) }
                    }
                }
            }
        }
        .task {
            guard let updates else { return }
            snapshot = await updates.snapshot()
            for await value in updates.snapshots() {
                snapshot = value
            }
        }
        .alert(L10n.updatesDownloadAndInstall(), isPresented: $confirmInstall, presenting: snapshot.offer?.identity) { offer in
            Button(L10n.updatesInstall()) { install(offer) }
            Button(L10n.updatesCancel(), role: .cancel) {}
        } message: { _ in
            Text(L10n.updatesRestartExplanation())
        }
        .onChange(of: snapshot.offer?.identity) { _, _ in notesVisible = false }
        .onChange(of: snapshot.status) { previous, current in
            if case .downloading(_, let bytes) = current,
               case .downloading(let offer, let prior) = previous {
                let step = max(1, offer.identity.size / 4)
                guard prior / step != bytes / step else { return }
            }
            guard snapshot.canCheck, current != .firstCheck else { return }
            AccessibilityNotification.Announcement(statusText).post()
        }
    }

    private var identity: AboutPanel.Lines {
        AboutPanel.Lines(info: Bundle.main.infoDictionary ?? [:])
    }

    private func date(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        return VStack(alignment: .leading, spacing: 7, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(nsColor: FabricColor.color(.fixed(.cardBackground), contrast: contrast)), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: FabricColor.color(.fixed(.hairline), contrast: contrast))))
    }

    private func detail(_ words: String) -> some View {
        PrefsText(words, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var installHelp: String {
        if snapshot.managed { return L10n.updatesManaged() }
        if !snapshot.canCheck { return L10n.updatesUnavailableBuild() }
        if !snapshot.canInstall { return L10n.updatesDiscoveryOnly() }
        if !snapshot.preferences.checks { return L10n.updatesInstallsNeedChecks() }
        return L10n.updatesInstallsHelp()
    }

    private func switchRow(_ title: String, help: String, value: Bool, disabled: Bool, change: @escaping (Bool) -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                change(!value)
            } label: {
                VStack(alignment: .leading, spacing: FormSectionMetrics.switchHelpGap) {
                    PrefsText(title, role: .prefsSectionTitle, colour: .fixed(.bodyText))
                    detail(help)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .focusable(false)
            .accessibilityHidden(true)
            SoftwareUpdateSwitch(title: title, help: help, value: value, enabled: !disabled, change: change)
                .fixedSize()
                .opacity(disabled ? 0.5 : 1)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var status: some View {
        PrefsText(statusText, role: .prefsSectionTitle, colour: .fixed(.bodyText))
            .fixedSize(horizontal: false, vertical: true)
        if case .failed(let problem) = snapshot.status, problemText(problem) != statusText {
            detail(problemText(problem))
        }
        if case .downloading(let offer, let received) = snapshot.status {
            ProgressMeter(fraction: Double(received) / Double(offer.identity.size),
                          track: Color(nsColor: FabricColor.color(.fixed(.hairline), contrast: contrast)),
                          fill: .accentColor, label: statusText)
        } else if snapshot.status == .checking {
            ProgressView().controlSize(.small).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var actions: some View {
        switch snapshot.status {
        case .available(let offer) where snapshot.canInstall:
            Button(L10n.updatesDownloadAndInstall()) { confirmInstall = true }.buttonStyle(PrefsButtonStyle(.primary))
            notesButton(offer)
        case .available(let offer):
            Button { open(offer.notesURL) } label: { Text(verbatim: L10n.updatesDownloadFromGitHub()) }
                .buttonStyle(PrefsButtonStyle())
            notesButton(offer)
        case .waiting(let offer, .network):
            Button(L10n.updatesDownloadNow()) { confirmInstall = true }.buttonStyle(PrefsButtonStyle(.primary))
            notesButton(offer)
        case .ready(let offer), .waiting(let offer, _):
            Button(L10n.updatesRestartNow()) { install(offer.identity) }.buttonStyle(PrefsButtonStyle(.primary))
            Button(L10n.updatesRemindTomorrow()) { perform { try await $0.snooze(offer.identity) } }.buttonStyle(PrefsButtonStyle())
            notesButton(offer)
        case .downloading(let offer, _), .verifying(let offer):
            Button(L10n.updatesCancel()) { cancel(offer) }.buttonStyle(PrefsButtonStyle())
        case .checking, .installing:
            EmptyView()
        case .failed(.managed):
            EmptyView()
        case .failed(.couldNotVerify) where snapshot.canInstall:
            if let offer = snapshot.offer {
                Button(L10n.updatesDownloadAndInstall()) { confirmInstall = true }.buttonStyle(PrefsButtonStyle(.primary))
                notesButton(offer)
            }
        case .failed(.protectedLocation), .failed(.moveToApplications), .failed(.anotherCopy):
            Button(L10n.updatesOpenStable()) { open(GitHubLatestRelease.stableDownloadURL) }.buttonStyle(PrefsButtonStyle())
        default:
            if snapshot.canCheck {
                Button(snapshot.status.isFailure ? L10n.updatesTryAgain() : L10n.updatesCheckNow()) {
                    perform { await $0.checkNow() }
                }.buttonStyle(PrefsButtonStyle(.primary))
                if let offer = snapshot.offer { notesButton(offer) }
            }
            Button(L10n.updatesOpenReleases()) { open(GitHubLatestRelease.releasesURL) }.buttonStyle(PrefsButtonStyle())
        }
    }

    private func notesButton(_ offer: UpdateOffer) -> some View {
        Button(L10n.updatesNotes()) {
            if offer.notes.isEmpty { open(offer.notesURL) }
            else { notesVisible.toggle() }
        }.buttonStyle(.link)
    }

    private var statusText: String {
        switch snapshot.status {
        case .firstCheck:
            if !snapshot.canCheck { return L10n.updatesUnavailableBuild() }
            if !snapshot.preferences.checks { return L10n.updatesDisabled() }
            return L10n.updatesNeverChecked()
        case .checking: return L10n.updatesChecking()
        case .current: return L10n.updatesCurrent()
        case .ahead: return L10n.updatesAhead()
        case .available(let offer): return L10n.updatesAvailable(version: offer.version.description)
        case .downloading(let offer, let bytes):
            return L10n.updatesDownloading(version: offer.version.description,
                                          downloaded: LocalPaneCopy.size(bytes), total: LocalPaneCopy.size(offer.identity.size))
        case .verifying: return L10n.updatesVerifying()
        case .ready(let offer), .waiting(let offer, .activeSession): return L10n.updatesReady(version: offer.version.description)
        case .waiting(_, .call): return L10n.updatesWaitingCall()
        case .waiting(_, .finishingWork): return L10n.updatesFinishingWork()
        case .waiting(_, .otherCopy): return L10n.updatesOtherCopy()
        case .waiting(_, .network): return L10n.updatesWaitingNetwork()
        case .waiting(_, .power): return L10n.updatesWaitingPower()
        case .waiting(_, .diskSpace): return L10n.updatesWaitingDisk()
        case .installing(let offer): return L10n.updatesInstalling(version: offer.version.description)
        case .failed(let problem):
            switch problem {
            case .network, .rateLimited, .unavailable, .invalidRelease, .missingInstaller: return L10n.updatesFailed()
            default: return problemText(problem)
            }
        }
    }

    private func problemText(_ problem: UpdateProblem) -> String {
        switch problem {
        case .unavailable: L10n.updatesUnavailable()
        case .network: L10n.updatesNetwork()
        case .rateLimited(let retry): L10n.updatesRateLimited(date: date(retry))
        case .invalidRelease, .missingInstaller: L10n.updatesInvalidRelease()
        case .invalidDownload, .couldNotVerify: L10n.updatesVerificationFailed()
        case .incompatible(let version): L10n.updatesIncompatible(version: version)
        case .protectedLocation: L10n.updatesProtected()
        case .moveToApplications: L10n.updatesMove()
        case .anotherCopy: L10n.updatesOtherCopy()
        case .managed: L10n.updatesManaged()
        case .insufficientSpace: L10n.updatesWaitingDisk()
        case .busy: L10n.updatesFinishingWork()
        case .needsRepair: L10n.updatesRepair()
        }
    }

    private func install(_ offer: UpdateOffer.Identity) { perform { try await $0.installOnce(offer) } }
    private func cancel(_ offer: UpdateOffer) { perform { try await $0.cancel(offer.identity) } }

    private func perform(_ work: @escaping @MainActor (UpdateCoordinator) async throws -> Void) {
        guard let updates else { return }
        tasks.spawn {
            actionProblem = nil
            do { try await work(updates) }
            catch { actionProblem = error as? UpdateProblem ?? .needsRepair }
            snapshot = await updates.snapshot()
        }
    }
}

/// The same AppKit switch used by Fabric’s room and administration forms.
private struct SoftwareUpdateSwitch: NSViewRepresentable {
    let title: String
    let help: String
    let value: Bool
    let enabled: Bool
    let change: (Bool) -> Void

    func makeCoordinator() -> Action { Action(change: change) }

    func makeNSView(context: Context) -> FormToggle {
        let control = FormToggle()
        control.target = context.coordinator
        control.action = #selector(Action.changed(_:))
        control.setVoiceOverLabel(title)
        control.setVoiceOverHelp(help)
        return control
    }

    func updateNSView(_ control: FormToggle, context: Context) {
        context.coordinator.change = change
        if control.accessibilityHelp() != help { control.setVoiceOverHelp(help) }
        control.state = value ? .on : .off
        control.isEnabled = enabled
    }

    final class Action: NSObject {
        var change: (Bool) -> Void

        init(change: @escaping (Bool) -> Void) { self.change = change }

        @objc func changed(_ sender: NSButton) { change(sender.state == .on) }
    }
}

private extension UpdateStatus {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
