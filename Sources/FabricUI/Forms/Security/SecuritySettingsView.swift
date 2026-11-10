internal import FabricAccount
internal import FabricE2EE
internal import FabricPresentation
internal import SwiftUI

/// The encryption section of Settings › Privacy & Security (DESIGN.md 3.24.6, 3.14.11, 3.14.12) over
/// `SecurityModel`'s read of the account and `SecurityActionModel`'s one running action: the This Mac, Recovery, Key
/// backup and Message keys rows in one card, each row's line, fix and link from the facts it reads (the identity state,
/// the configuration verdict, the stored `m.key_backup` choice and what the backup does).
///
/// Buttons that need input open a sheet (`SecurityInputSheet`); everything else starts its action directly, and the
/// strip above the card shows each action to its typed end. A key storage fix runs the verdict's own repair
/// (`SecurityRepairOffer`). While an action runs or waits for its confirmation the card waits. Until W14.9's Privacy &
/// Security pane hosts the slot views in its own card, this view draws the section itself in the pane's layout.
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
    /// The Key backup checkbox's confirmation.
    @State private var toggle: KeyBackupToggle
    /// The input sheet that is open.
    @State private var sheet: SecurityInputSheet?

    /// The section over `overview` and `actions`.
    init(overview: SecurityModel, actions: SecurityActionModel, chooser: any FileChoosing) {
        self.overview = overview
        self.actions = actions
        self.chooser = chooser
        _toggle = State(initialValue: KeyBackupToggle(actions: actions))
    }

    /// The section.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SecurityActionStatusView(model: actions).frame(maxWidth: PreferencesRows.measure, alignment: .leading)
                PrefsSection(SecurityRowCopy.sectionTitle) {
                    SecurityEncryptionCard(content: content, running: running, locked: actions.isBusy, perform: perform)
                }
            }
            .padding(.horizontal, 32).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $sheet) { sheet in
            SecurityInputSheetView(sheet: sheet, actions: actions, chooser: chooser) { self.sheet = nil }
        }
        .alert(SecurityRowCopy.turnOffTitle, isPresented: asking) {
            Button(SecurityRowCopy.cancel, role: .cancel) { toggle.cancelTurnOff() }.accessibilityLabel(SecurityRowCopy.cancel)
            Button(SecurityRowCopy.turnOff) { toggle.confirmTurnOff() }.accessibilityLabel(SecurityRowCopy.turnOff)
        } message: {
            Text(SecurityRowCopy.turnOffMessage)
        }
    }

    /// Whether the turn-off alert shows.
    private var asking: Binding<Bool> {
        Binding(get: { toggle.state == .askingToTurnOff }, set: { shown in if !shown { toggle.cancelTurnOff() } })
    }

    /// The card's rows from the overview: the first read shows the rows waiting; a guest's slots report nothing.
    private var content: SecurityEncryptionContent {
        let loaded: SecurityOverview? =
            switch overview.content {
            case .loading, .failed: nil
            case .loaded(let loaded), .failedKeeping(let loaded, _): loaded
            }
        return Self.content(of: loaded, fullAccount: actions.availability(of: .enableBackup) != .needsFullAccount)
    }

    /// The card's rows for `overview` (nil while the first read runs) (`SecurityEncryptionContent`).
    static func content(of overview: SecurityOverview?, fullAccount: Bool) -> SecurityEncryptionContent {
        SecurityEncryptionContent(overview, fullAccount: fullAccount)
    }

    /// The row whose action runs.
    private var running: SecuritySlot? {
        guard case .running(let action) = actions.state else {
            return nil
        }
        return Self.slot(of: action)
    }

    /// The row an action belongs to.
    static func slot(of action: SecurityAction) -> SecuritySlot {
        switch action {
        case .bootstrapCrossSigning, .resetIdentity, .startVerification, .withdrawVerification, .acknowledgeIdentityChange: .thisMac
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .storeHeldSecrets, .reencryptUnderDefault, .removeOtherCopies, .resetBackup,
            .resetBackupLosingKeys:
            .recovery
        case .enableBackup, .disableBackup: .keyBackup
        case .exportKeys, .importKeys: .messageKeys
        }
    }

    /// Carries a control's request out.
    private func perform(_ action: SecuritySlotAction) {
        let verdict: CryptoConfigurationVerdict? =
            switch overview.content {
            case .loading, .failed: nil
            case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.keyStorage
            }
        switch Self.step(for: action, keyStorage: verdict) {
        case .begin(let action): actions.begin(action)
        case .sheet(let next): sheet = next
        case .setKeyBackup(let on): toggle.set(on)
        case nil: break
        }
    }

    /// What the pane does for a control's request while the key storage verdict is `keyStorage` (nil before the first
    /// read): a This Mac control starts its action or opens the recovery entry; a key storage fix runs the verdict's own
    /// repair, through the sheet that collects the key it needs; Reset Key Backup… asks for the recovery key first, so the
    /// new backup key is stored under it (the link is offered only for verdicts that a default key exists for).
    static func step(for action: SecuritySlotAction, keyStorage: CryptoConfigurationVerdict?) -> SecurityPaneStep? {
        switch action {
        case .thisMac(.verifyWithAnotherDevice): .begin(.startVerification(.ownDevices))
        case .thisMac(.enterRecoveryKey), .recoveryLink(.enterRecoveryKey): .sheet(.enterRecovery)
        case .thisMac(.setUpEncryption): .begin(.bootstrapCrossSigning)
        case .thisMac(.acceptNewIdentity): .begin(.acknowledgeIdentityChange)
        case .thisMac(.resetIdentity): .begin(.resetIdentity)
        case .repair(.changeRecoveryKey): .sheet(.changeRecoveryKey)
        case .repair: keyStorage.flatMap(Self.repair(of:))
        case .recoveryLink(.resetKeyBackup): .sheet(.resetBackup)
        case .setKeyBackup(let on): .setKeyBackup(on)
        case .exportKeys: .sheet(.exportKeys)
        case .importKeys: .sheet(.importKeys)
        }
    }

    /// The verdict's repair (EI 1.26: every repair comes from the verdict): one that needs the recovery key or a new
    /// key's choice opens its sheet, one that needs nothing more starts (Remove Other Copies… through its consent), and
    /// one no action performs offers nothing.
    static func repair(of verdict: CryptoConfigurationVerdict) -> SecurityPaneStep? {
        let offer = SecurityRepairOffer(verdict.repair)
        switch offer {
        case .nothing, .waitForData, .notYetAvailable: return nil
        case .setUpRecovery: return .sheet(.setUpRecovery)
        case .storeHeldSecrets, .reencryptUnderDefault, .enterRecoveryOrResetBackup: return .sheet(.repair(offer))
        case .removeOtherCopies, .verifyThisDevice: return offer.actions(recovery: nil, otherKey: nil, choice: nil).first.map(SecurityPaneStep.begin)
        }
    }
}

/// What the security pane does for one control's request.
enum SecurityPaneStep: Equatable {
    /// Start the action (a destructive one asks for its confirmation first).
    case begin(SecurityAction)
    /// Open the sheet that collects the action's input.
    case sheet(SecurityInputSheet)
    /// Set the Key backup checkbox, which asks before turning backup off.
    case setKeyBackup(Bool)
}
