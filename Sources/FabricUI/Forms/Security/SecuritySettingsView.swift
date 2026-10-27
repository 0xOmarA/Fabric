internal import FabricE2EE
internal import FabricPresentation
internal import SwiftUI

/// The security pane (ES 1.8.11): this device's standing, recovery, key backup, room-key files, verification and the
/// identity reset, over `SecurityModel`'s read of the account and `SecurityActionModel`'s one running action.
///
/// Buttons that need input open a sheet (`SecurityInputSheet`); everything else starts its action directly, and the
/// strip at the top shows each action to its typed end.
///
/// ```swift
/// SecuritySettingsView(overview: security, actions: actions, chooser: PanelFileChooser())
/// ```
struct SecuritySettingsView: View {
    /// The account's security state.
    let overview: SecurityModel
    /// The one running action.
    let actions: SecurityActionModel
    /// Picks the files of key export and import.
    let chooser: any FileChoosing
    /// The input sheet that is open.
    @State private var sheet: SecurityInputSheet?

    /// The pane.
    var body: some View {
        Form {
            SecurityActionStatusView(model: actions)
            Section {
                standing
            }
            Section {
                recoveryButtons
                backupButtons
            }
            Section {
                button(SecurityCopy.exportKeys) { sheet = .exportKeys }
                button(SecurityCopy.importKeys) { sheet = .importKeys }
            }
            Section {
                button(SecurityCopy.resetIdentity) { actions.begin(.resetIdentity) }
            }
        }
        .formStyle(.grouped)
        .disabled(isBusy)
        .sheet(item: $sheet) { sheet in
            SecurityInputSheetView(sheet: sheet, actions: actions, chooser: chooser) { self.sheet = nil }
        }
    }

    /// Whether an action runs or waits for confirmation, so the other buttons wait.
    private var isBusy: Bool {
        switch actions.state {
        case .idle, .finished: false
        case .confirming, .running: true
        }
    }

    /// What the pane says about this device and its identity.
    @ViewBuilder private var standing: some View {
        switch overview.content {
        case .loading, .failed:
            Text(SecurityPaneCopy.loading)
        case .loaded(let loaded), .failedKeeping(let loaded, _):
            identity(loaded.identity)
            recoveryLine(loaded.recovery)
        }
    }

    /// The identity line with the one button its state calls for.
    @ViewBuilder private func identity(_ state: OwnIdentityState) -> some View {
        switch state {
        case .loading:
            Text(SecurityPaneCopy.loading)
        case .noIdentity:
            Text(SecurityPaneCopy.noIdentity)
            button(SecurityPaneCopy.createIdentity) { actions.begin(.bootstrapCrossSigning) }
                .gated(actions.availability(of: .bootstrapCrossSigning), .crossSigning)
        case .thisDeviceUnverified(let options):
            Text(SecurityPaneCopy.unverified)
            if !options.verifiers.isEmpty {
                button(SecurityCopy.verifyThisDevice) { actions.begin(.startVerification(.ownDevices)) }
            }
        case .verified:
            Label(SecurityPaneCopy.verified, systemImage: LegacyStyle.securityVerifiedSymbol)
        case .identityChanged:
            Text(SecurityPaneCopy.identityChanged)
            button(SecurityPaneCopy.acknowledge) { actions.begin(.acknowledgeIdentityChange) }
        }
    }

    /// The recovery line.
    @ViewBuilder private func recoveryLine(_ state: SecretStorageState) -> some View {
        switch state {
        case .notLoaded: Text(SecurityPaneCopy.recoveryLoading)
        case .loaded(.configured): Text(SecurityPaneCopy.recoveryConfigured)
        case .loaded(.notConfigured): Text(SecurityPaneCopy.recoveryMissing)
        }
    }

    /// The recovery buttons the state calls for.
    @ViewBuilder private var recoveryButtons: some View {
        if case .loaded(let loaded) = overview.content, case .loaded(let setup) = loaded.recovery {
            Group {
                switch setup {
                case .notConfigured:
                    button(SecurityCopy.setUpRecovery) { sheet = .setUpRecovery }
                case .configured:
                    button(SecurityCopy.changeRecoveryKey) { sheet = .changeRecoveryKey }
                    button(SecurityCopy.enterRecovery) { sheet = .enterRecovery }
                }
            }
            .gated(actions.availability(of: .enableBackup), .recoveryAndBackup)
        }
    }

    /// The backup buttons.
    @ViewBuilder private var backupButtons: some View {
        Group {
            button(SecurityCopy.enableBackup) { actions.begin(.enableBackup) }
            button(SecurityCopy.resetBackup) { actions.begin(.resetBackup) }
        }
        .gated(actions.availability(of: .enableBackup), .recoveryAndBackup)
    }

    /// A button with a text label.
    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text(title)
        }
    }
}
