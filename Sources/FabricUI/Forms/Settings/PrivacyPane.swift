internal import FabricCore
internal import AppKit
internal import FabricE2EE
package import FabricPresentation
internal import Observation
package import SwiftUI

/// The sentences of Privacy & Security (3.24.6).
nonisolated package enum PrivacyCopy {
    /// Invitations.
    package static let invitations = "Invitations"
    /// Allow invitations.
    package static let allowInvitations = "Allow invitations"
    /// Blocked people.
    package static let blocked = "Blocked people"
    /// Its description.
    package static let blockedDescription = "You don't see messages, invitations or calls from people you block."
    /// The empty well.
    package static let noBlocked = "No Blocked People"
    /// Block Someone….
    package static let blockSomeone = "Block Someone…"
    /// The block sheet's title.
    package static let blockTitle = "Block Someone"
    /// Its field.
    package static let blockField = "@name:example.org"
    /// Block.
    package static let block = "Block"
    /// Cancel.
    package static let cancel = "Cancel"
    /// Encryption.
    package static let encryption = "Encryption"
    /// The This Mac row.
    package static let thisMac = "This Mac"
    /// The Recovery row.
    package static let recovery = "Recovery"
    /// The Key backup row.
    package static let keyBackup = "Key backup"
    /// The Message keys row.
    package static let messageKeys = "Message keys"
    /// Export Keys….
    package static let exportKeys = "Export Keys…"
    /// Import Keys….
    package static let importKeys = "Import Keys…"
    /// Send message keys to.
    package static let sendKeysTo = "Send message keys to"
    /// Its items, default first.
    package static let sharingPolicies = ["Devices Their Owners Verified", "Also People Who Don't Verify", "Only People I've Verified"]
    /// Its help.
    package static let sendKeysHelp =
        "Devices that don't get keys can't read your new messages in encrypted conversations. People who don't verify haven't set up verification at all."
    /// The This Mac row's unverified line.
    package static let macUnverified = "This Mac isn't verified."
    /// The This Mac row's verified line.
    package static let macVerified = "This Mac is verified."
    /// Verify This Mac….
    package static let verifyMac = "Verify This Mac…"
    /// Set Up Recovery….
    package static let setUpRecovery = "Set Up Recovery…"
    /// Turn on key backup.
    package static let turnOnBackup = "Turn On Key Backup"
    /// The key backup line.
    package static let backupLine = "Message keys are backed up to your server once backup is on."
    /// The guest line.
    package static let guestLine = "With a full account you can also choose who may invite you, block people, verify this Mac and set up recovery and key backup."

    /// The help of Allow invitations.
    package static func allowInvitationsHelp(_ server: String) -> String {
        "When this is off, \(server) refuses invitations to you, so they don't reach any of your devices."
    }

    /// A remove button's label.
    package static func unblock(_ name: String) -> String {
        "Unblock \(name)"
    }
}

/// A person on the blocked list.
nonisolated package struct BlockedPerson: Sendable, Hashable {
    /// The user ID.
    package let userId: String
    /// The display name, when known.
    package let name: String?

    /// A person of their parts.
    package init(userId: String, name: String?) {
        self.userId = userId
        self.name = name
    }
}

/// What Privacy & Security shows for the chosen account (3.24.6). A row whose value is nil is absent.
nonisolated package struct PrivacyFacts: Sendable, Equatable {
    /// The account.
    package var account: SettingsAccount
    /// The server's name.
    package var server: String
    /// Allow invitations, on servers that advertise v1.18 (full accounts).
    package var allowInvitations: Bool?
    /// The blocked people, sorted by name (full accounts); nil while absent.
    package var blocked: [BlockedPerson]?
    /// The chosen key-sharing policy's index in `PrivacyCopy.sharingPolicies`, when the composition can write it.
    package var sharingPolicy: Int?

    /// Facts of their parts.
    package init(account: SettingsAccount, server: String, allowInvitations: Bool?, blocked: [BlockedPerson]?, sharingPolicy: Int?) {
        self.account = account
        self.server = server
        self.allowInvitations = allowInvitations
        self.blocked = blocked
        self.sharingPolicy = sharingPolicy
    }
}

/// What Privacy & Security's rows do.
nonisolated package enum PrivacyAction: Sendable, Hashable {
    /// Allow invitations.
    case allowInvitations(Bool)
    /// Unblock a user.
    case unblock(String)
    /// Block a user.
    case block(String)
    /// Choose the key-sharing policy.
    case sharingPolicy(Int)
}

/// Privacy & Security's model: the chosen account's facts and the action its rows carry out; the encryption card's
/// rows read the account's security models.
package final class PrivacyPaneModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The facts.
    private var storedFacts: PrivacyFacts
    /// Carries out an action.
    package let perform: (PrivacyAction) -> Void
    /// The account's security overview, for the encryption card.
    package let security: SecurityModel?
    /// The account's security actions.
    package let securityActions: SecurityActionModel?

    /// A model over `facts`.
    package init(facts: PrivacyFacts, security: SecurityModel?, securityActions: SecurityActionModel?, perform: @escaping (PrivacyAction) -> Void) {
        storedFacts = facts
        self.security = security
        self.securityActions = securityActions
        self.perform = perform
    }

    /// The facts shown.
    package var facts: PrivacyFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// The composition read new facts.
    package func show(_ facts: PrivacyFacts) {
        guard facts != storedFacts else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.facts) {
            storedFacts = facts
        }
    }
}

/// Settings › Privacy & Security (3.24.6): the Account pop-up with two or more accounts, Invitations, Blocked people and
/// the encryption card.
struct PrivacyPane: View {
    /// The pane's model.
    let model: PrivacyPaneModel
    /// The Account pop-up, when two or more accounts are signed in.
    let accountPicker: AnyView?
    /// The save and open panels of the key sheets.
    let chooser: any FileChoosing
    /// The block sheet's field, while it shows.
    @State private var blocking: String?
    /// The key sheet shown.
    @State private var sheet: SecurityInputSheet?

    /// The pane.
    var body: some View {
        let facts = model.facts
        let guest = facts.account.isGuest
        VStack(alignment: .leading, spacing: 0) {
            if let accountPicker {
                accountPicker
            }
            if let allow = facts.allowInvitations {
                PrefsSection(PrivacyCopy.invitations) {
                    PrefsCheckboxRow(
                        PrivacyCopy.allowInvitations, help: PrivacyCopy.allowInvitationsHelp(facts.server),
                        isOn: Binding(get: { allow }, set: { model.perform(.allowInvitations($0)) }))
                }
                PrefsSectionDivider()
            }
            if let blocked = facts.blocked {
                PrefsSection(PrivacyCopy.blocked, description: PrivacyCopy.blockedDescription) {
                    PrefsListCard(
                        rows: blocked.map(\.userId), empty: PrivacyCopy.noBlocked,
                        removal: PrefsRowRemoval(
                            label: { id in PrivacyCopy.unblock(blocked.first { $0.userId == id }?.name ?? id) }, action: { model.perform(.unblock($0)) }),
                        add: PrefsButton(PrivacyCopy.blockSomeone) { blocking = "" }
                    ) { id in
                        BlockedRow(person: blocked.first { $0.userId == id } ?? BlockedPerson(userId: id, name: nil))
                    }
                    .padding(.bottom, 10)
                }
                PrefsSectionDivider()
            }
            if guest {
                PrefsText(PrivacyCopy.guestLine, role: .prefsDescription, colour: .fixed(.metaText)).padding(.bottom, 12)
            }
            PrefsSection(PrivacyCopy.encryption) {
                EncryptionCard(model: model, guest: guest) { sheet = $0 }
            }
        }
        .sheet(item: $sheet) { shown in
            if let actions = model.securityActions {
                SecurityInputSheetView(sheet: shown, actions: actions, chooser: chooser) { sheet = nil }
            }
        }
        .sheet(isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } })) {
            BlockSheet(text: Binding(get: { blocking ?? "" }, set: { blocking = $0 })) { user in
                if let user {
                    model.perform(.block(user))
                }
                blocking = nil
            }
        }
    }
}

/// A blocked person's row: the 28 pt monogram, the name and the user ID.
private struct BlockedRow: View {
    /// The person.
    let person: BlockedPerson

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            Image(
                nsImage: MonogramRenderer.image(
                    MonogramInitials.person(name: person.name, userID: person.userId, side: 28, locale: .current), hue: MonogramPalette.hue(for: person.userId),
                    side: 28)
            )
            .resizable().frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: FabricMetric.avatarRadius(side: 28), style: .continuous))
            .accessibilityHidden(true)
            PrefsText(person.name ?? person.userId, role: .prefsBody, colour: .fixed(.bodyText)).lineLimit(1)
            if person.name != nil {
                PrefsText(person.userId, role: .prefsDescription, colour: .fixed(.metaText)).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Block Someone sheet: one field, Cancel and Block.
private struct BlockSheet: View {
    /// The typed user ID.
    @Binding var text: String
    /// Ends the sheet with the user ID to block, or nothing.
    let finish: (String?) -> Void

    /// The sheet.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PrefsText(PrivacyCopy.blockTitle, role: .prefsSectionTitle, colour: .fixed(.bodyText))
            TextField(PrivacyCopy.blockField, text: $text).textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel(PrivacyCopy.blockField)
            HStack {
                Spacer()
                Button(PrivacyCopy.cancel) { finish(nil) }.keyboardShortcut(.cancelAction).accessibilityLabel(PrivacyCopy.cancel)
                Button(PrivacyCopy.block) { finish(text) }.keyboardShortcut(.defaultAction).accessibilityLabel(PrivacyCopy.block)
                    .disabled(!(text.hasPrefix("@") && text.contains(":")))
            }
        }
        .padding(20).frame(width: 420)
    }
}

/// The encryption card (3.24.6): This Mac, Recovery, Key backup, Message keys and Send message keys to, each row its
/// title in `prefsLabel` over its line and button; a guest's card holds Message keys and Send message keys to.
private struct EncryptionCard: View {
    /// The pane's model.
    let model: PrivacyPaneModel
    /// Whether the chosen account is a guest.
    let guest: Bool
    /// Opens a key sheet.
    let open: (SecurityInputSheet) -> Void
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !guest {
                thisMac
                divider
                recovery
                divider
                backup
                divider
            }
            HStack(alignment: .center, spacing: 8) {
                PrefsText(PrivacyCopy.messageKeys, role: .prefsLabel, colour: .fixed(.bodyText))
                Spacer(minLength: 8)
                Button(PrivacyCopy.exportKeys) { open(.exportKeys) }.accessibilityLabel(PrivacyCopy.exportKeys)
                Button(PrivacyCopy.importKeys) { open(.importKeys) }.accessibilityLabel(PrivacyCopy.importKeys)
            }
            .padding(.vertical, 14).padding(.horizontal, 16)
            if let policy = model.facts.sharingPolicy {
                divider
                row(PrivacyCopy.sendKeysTo) {
                    VStack(alignment: .leading, spacing: 4) {
                        PopUpButton(items: PrivacyCopy.sharingPolicies, selection: Binding(get: { policy }, set: { model.perform(.sharingPolicy($0)) }))
                            .fixedSize().accessibilityLabel(PrivacyCopy.sendKeysTo)
                        PrefsText(PrivacyCopy.sendKeysHelp, role: .prefsHelp, colour: .fixed(.metaText))
                    }
                }
            }
        }
        .frame(width: PreferencesRows.measure, alignment: .leading)
        .background(colour(.cardBackground))
        .clipShape(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous).strokeBorder(colour(.hairline), lineWidth: 1))
        .padding(.bottom, 10)
    }

    /// This Mac's line and Verify This Mac….
    @ViewBuilder private var thisMac: some View {
        let identity = loaded?.identity
        row(PrivacyCopy.thisMac) {
            switch identity {
            case .verified:
                line(PrivacyCopy.macVerified, button: nil)
            case .thisDeviceUnverified:
                line(PrivacyCopy.macUnverified, button: (PrivacyCopy.verifyMac, { model.securityActions?.begin(.startVerification(.ownDevices)) }))
            case .noIdentity:
                line(SecurityPaneCopy.noIdentity, button: (SecurityPaneCopy.createIdentity, { model.securityActions?.begin(.bootstrapCrossSigning) }))
            case .identityChanged:
                line(SecurityPaneCopy.identityChanged, button: (SecurityPaneCopy.acknowledge, { model.securityActions?.begin(.acknowledgeIdentityChange) }))
            case .loading, nil:
                line(SecurityPaneCopy.loading, button: nil)
            }
        }
    }

    /// Recovery's line and its button.
    @ViewBuilder private var recovery: some View {
        row(PrivacyCopy.recovery) {
            switch loaded?.recovery {
            case .loaded(.configured):
                line(SecurityPaneCopy.recoveryConfigured, button: (SecurityCopy.changeRecoveryKey, { open(.changeRecoveryKey) }))
            case .loaded(.notConfigured):
                line(SecurityPaneCopy.recoveryMissing, button: (PrivacyCopy.setUpRecovery, { open(.setUpRecovery) }))
            case .notLoaded, nil:
                line(SecurityPaneCopy.recoveryLoading, button: nil)
            }
        }
    }

    /// Key backup's line and its button.
    private var backup: some View {
        row(PrivacyCopy.keyBackup) {
            line(PrivacyCopy.backupLine, button: (PrivacyCopy.turnOnBackup, { model.securityActions?.begin(.enableBackup) }))
        }
    }

    /// The overview, once read.
    private var loaded: SecurityOverview? {
        switch model.security?.content {
        case .loaded(let overview), .failedKeeping(let overview, _): overview
        default: nil
        }
    }

    /// A card row: 14 pt above and below, 16 pt at the sides, the title in `prefsLabel`, 4 pt, the row's content.
    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            PrefsText(title, role: .prefsLabel, colour: .fixed(.bodyText))
            content()
        }
        .padding(.vertical, 14).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    /// A status line with at most one regular push button trailing.
    private func line(_ sentence: String, button: (String, () -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            PrefsText(sentence, role: .prefsDescription, colour: .fixed(.metaText))
            if let button {
                Spacer(minLength: 8)
                Button(button.0, action: button.1).accessibilityLabel(button.0)
            }
        }
    }

    /// The hairline between rows.
    private var divider: some View {
        Rectangle().fill(colour(.hairline)).frame(height: 1)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

extension SettingsPaneViews {
    /// Privacy & Security for the chosen account, with the Account pop-up when two or more accounts are signed in.
    package static func privacy(_ model: PrivacyPaneModel, settings: SettingsModel, chooser: any FileChoosing) -> AnyView {
        AnyView(PrivacyPane(model: model, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil, chooser: chooser))
    }
}
