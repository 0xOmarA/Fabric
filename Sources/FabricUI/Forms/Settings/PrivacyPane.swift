internal import FabricComponents
package import FabricAccount
package import FabricCore
internal import AppKit
package import FabricE2EE
internal import FabricProtocol
internal import FabricStrings
package import FabricPresentation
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
    package static let noBlocked = "You haven't blocked anyone yet."
    /// Block Someone….
    package static let blockSomeone = "Block Someone…"
    /// The block sheet's title.
    package static let blockTitle = "Block someone"
    /// Its field.
    package static let blockField = "@name:example.org"
    /// Block.
    package static let block = "Block"
    /// Under Block Someone's field when the text is not a user ID.
    package static let blockNotAUserID = "That isn't a user ID. A user ID looks like @name:example.org."
    /// Block Someone's field label.
    package static let blockFieldLabel = "User ID"
    /// Block Someone's line under the field, which stays while the person types.
    package static let blockHelp = "Enter the person's user ID, like @name:example.org."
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
    /// Its items, the most open first, each with the title it shows.
    package static let sharingPolicies: [(policy: SharingPolicy, title: String)] = [
        (.allDevices, L10n.privacyKeysEveryone()), (.crossSignedOnly, "Devices Their Owners Verified"), (.crossSignedOrIdentityless, "Also People Who Don't Verify"),
        (.verifiedUsersOnly, "Only People I've Verified"),
    ]
    /// The line under the choice of every device: the risk it takes.
    package static var sendKeysEveryoneHelp: String { L10n.detailsKeysEveryoneEffect() }
    /// The line after either help: widening the choice also opens the last week's messages to the devices it lets in.
    package static var sendKeysWidening: String { L10n.detailsKeysWidening() }
    /// Its help under the other choices.
    package static let sendKeysHelp =
        "Devices that don't get keys can't read your new messages in encrypted conversations. People who don't verify haven't set up verification at all."
    /// The This Mac row's unverified line.
    package static let macUnverified = "This Mac isn't verified."
    /// The This Mac row's verified line.
    package static let macVerified = "This Mac is verified."
    /// The This Mac row's line while no other device can verify it but recovery is set up.
    package static let macUnverifiedUseRecovery = "This Mac isn't verified. Enter your recovery key to verify it."
    /// The This Mac row's line while nothing can verify it.
    package static let macUnverifiedNoVerifier = "This Mac isn't verified, and none of your other devices can verify it."
    /// Verify This Mac….
    package static let verifyMac = "Verify This Mac…"
    /// This Mac's row while its encryption setup waits for the person: the server asked them to confirm it is them
    /// (their password, or signing in again with single sign-on) before the setup's first upload.
    package static let identitySetupNeedsYou = "Encryption setup needs you: your server asks you to confirm it's you."
    /// The same, when the server asks for a way of confirming that Fabric cannot offer: no button.
    package static let identitySetupNeedsUnsupported = "Encryption setup needs you, but your server asks for a way of confirming it's you that Fabric can't offer."
    /// The button that answers it: the password sheet, or the single sign-on page, as the account signs in.
    package static let continueIdentitySetup = "Continue…"
    /// Set Up Recovery….
    package static let setUpRecovery = "Set Up Recovery…"
    /// Recovery's line while this Mac keeps the key it made because the person has not confirmed they saved it.
    package static let recoveryKeyNotSaved = "Recovery is set up, but you haven't confirmed you saved your recovery key. This Mac keeps it until you do."
    /// Recovery's button then: the strip shows the key with its confirmation.
    package static let showRecoveryKey = "Show Recovery Key…"
    /// Recovery holds only some of the keys.
    package static let recoveryIncomplete = "Recovery is missing some of your keys. Enter your recovery key to store them."
    /// Recovery's keys are also stored under old recovery keys.
    package static let recoveryOtherCopies = "Old recovery keys can still unlock your keys."
    /// Remove Old Copies….
    package static let removeOldCopies = "Remove Old Copies…"
    /// An identity change is still being published.
    package static let recoveryFinishing = "Fabric is finishing a change to your keys."
    /// Key backup's checkbox.
    package static let backUpKeys = "Back up message keys"
    /// The backup is on and this Mac can use it.
    package static let backupOn = "Message keys are backed up to your server."
    /// The backup is off.
    package static let backupOff = "Your server keeps no copy of your message keys, so a new device can't read earlier messages."
    /// Another device of the account turned the backup off.
    package static let backupOffElsewhere = "Key backup was turned off on another device."
    /// The backup is on and keys are still on their way to it.
    package static func backingUp(_ remaining: Int) -> String {
        remaining == 1 ? "Backing up… 1 key left." : "Backing up… \(remaining) keys left."
    }
    /// This Mac can't use the backup.
    package static let backupUnreadable = "This Mac can't read your key backup. Enter your recovery key, or reset the backup."
    /// The backup's key is stored only under an older recovery key, which the Recovery row asks for.
    package static let backupUnderOlderKey =
        "Your key backup's key is stored under an older recovery key. Enter it under Recovery, or reset the backup if you no longer have it."
    /// The backup needs recovery first.
    package static let backupNeedsRecovery = "Set up recovery to back up your message keys."
    /// The backup waits for recovery's repair.
    package static let backupWaits = "Key backup can change once recovery is repaired."
    /// The backup's state is being read.
    package static let backupLoading = "Checking your key backup…"
    /// The encryption settings could not be read.
    package static let encryptionUnreadable = "Fabric couldn't read this account's encryption settings."
    /// A failed refresh has the last known values still in view.
    package static let encryptionRetained = "Fabric couldn't refresh these encryption settings. Showing the last values it read."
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

    /// The blocked people are being read.
    package static let blockedLoading = "Reading the people you blocked…"
    /// The blocked people could not be read.
    package static let blockedUnreadable = "Fabric couldn't read the people you blocked."
    /// An unblock that could not be recorded.
    package static func unblockFailed(_ name: String) -> String {
        "Fabric couldn't unblock \(name)."
    }

    /// A block that could not be recorded.
    package static func blockFailed(_ name: String) -> String {
        "Fabric couldn't block \(name)."
    }

    /// A block of the account's own user.
    package static let blockSelf = "You can't block yourself."
    /// A block or unblock a guest asked for.
    package static let blockNeedsFullAccount = "Blocking people needs a full account."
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

/// The Blocked people card (3.24.6): loading until the ignore list is first read, the people, or a read that failed.
nonisolated package enum BlockedCard: Sendable, Hashable {
    /// The first read has not answered.
    case loading
    /// The people, sorted.
    case listed([BlockedPerson])
    /// The first read failed.
    case failed

    /// The people the card lists.
    package var people: [BlockedPerson] {
        if case .listed(let people) = self {
            return people
        }
        return []
    }

    /// The card's line while it lists nobody: the read in progress, no one blocked, or the read that failed.
    package var line: String {
        switch self {
        case .loading: PrivacyCopy.blockedLoading
        case .listed: PrivacyCopy.noBlocked
        case .failed: PrivacyCopy.blockedUnreadable
        }
    }
}

/// A block or unblock that did not happen: the sentence under the card, and the action Try Again repeats when asking
/// again can help.
nonisolated package struct BlockFailure: Sendable, Hashable {
    /// Why it failed.
    package let sentence: String
    /// What Try Again does, or nothing.
    package let retry: PrivacyAction?

    /// A failure of its parts.
    package init(sentence: String, retry: PrivacyAction?) {
        self.sentence = sentence
        self.retry = retry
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
    /// The blocked people card (full accounts); nil while absent.
    package var blocked: BlockedCard?
    /// The last block or unblock that failed, until the next one.
    package var blockFailure: BlockFailure?
    /// The account's key-sharing policy, once read.
    package var sharingPolicy: SharingPolicy?

    /// Facts of their parts.
    package init(
        account: SettingsAccount, server: String, allowInvitations: Bool?, blocked: BlockedCard?, blockFailure: BlockFailure? = nil, sharingPolicy: SharingPolicy?
    ) {
        self.account = account
        self.server = server
        self.allowInvitations = allowInvitations
        self.blocked = blocked
        self.blockFailure = blockFailure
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
    /// Choose the account's key-sharing policy.
    case sharingPolicy(SharingPolicy)
    /// Read the blocked people again (Try Again on a failed read).
    case readBlocked
}

/// A sheet Privacy & Security shows for its account (3.24.6): one of the encryption card's sheets (a repair's recovery
/// key included), or Block Someone with the user ID typed so far.
package enum PrivacySheet: Sendable, Equatable {
    /// An encryption card's sheet.
    case encryption(EncryptionSheet)
    /// Block Someone, with its field's text.
    case block(String)
}

/// Privacy & Security's model: the chosen account's facts and the action its rows carry out; the encryption card's
/// rows read the account's security models. The sheet the pane shows is the model's, so it belongs to the account: a
/// pane drawn for another account shows none of it, and the account's departure closes it (`showSheet(nil)`).
package final class PrivacyPaneModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The facts.
    private var storedFacts: PrivacyFacts
    /// The sheet shown.
    private var storedSheet: PrivacySheet?
    /// Carries out an action.
    package let perform: (PrivacyAction) -> Void
    /// The account's security overview, for the encryption card.
    package let security: SecurityModel?
    /// The account's security actions.
    package let securityActions: SecurityActionModel?
    /// What the account may do (ES 1.4.7), which every encryption control is gated by; it follows a guest's upgrade.
    package let capabilities: LiveCapabilities
    /// A read of the overview the card shows in place of `security`'s (the gallery and the renders' states).
    private let fixedRead: EncryptionRead?

    /// A model over `facts`; `encryptionRead` fixes the encryption card's read (renders only).
    package init(
        facts: PrivacyFacts, security: SecurityModel?, securityActions: SecurityActionModel?, capabilities: LiveCapabilities = LiveCapabilities(.member),
        encryptionRead: EncryptionRead? = nil, perform: @escaping (PrivacyAction) -> Void
    ) {
        storedFacts = facts
        fixedRead = encryptionRead
        self.security = security
        self.securityActions = securityActions
        self.capabilities = capabilities
        self.perform = perform
    }

    /// The Key backup checkbox was set to `on`: on turns the backup on at once; off asks first in the card's
    /// confirmation strip ("Turn off key backup?", with what it loses), inside the account's pane.
    package func setKeyBackup(_ on: Bool) {
        securityActions?.begin(on ? .enableBackup : .disableBackup)
    }

    /// Where the encryption card's read stands.
    package var encryptionRead: EncryptionRead {
        fixedRead ?? EncryptionRead(security?.content)
    }

    /// Opens or performs an offered encryption control.
    func runEncryptionControl(_ control: EncryptionControl) {
        switch control {
        case .action(_, let action): securityActions?.begin(action)
        case .sheet(_, let sheet): showSheet(.encryption(sheet))
        }
    }

    /// Reads the same controls and availability as the active Privacy pane.
    package func shortcutAction(_ shortcut: PrivacySettingsShortcut) -> (() -> Void)? {
        guard sheet == nil else { return nil }
        switch shortcut {
        case .toggleInvitations:
            guard let allowed = facts.allowInvitations else { return nil }
            return { [weak self] in self?.perform(.allowInvitations(!allowed)) }
        case .blockUser:
            guard let blocked = facts.blocked, blocked != .loading else { return nil }
            return { [weak self] in self?.showSheet(.block("")) }
        case .retryBlocked:
            guard facts.blocked == .failed else { return nil }
            return { [weak self] in self?.perform(.readBlocked) }
        case .retryPrivacyChange:
            guard let retry = facts.blockFailure?.retry else { return nil }
            return { [weak self] in self?.perform(retry) }
        case .readEncryption:
            let status = securityActions.map { EncryptionStatus($0.state) } ?? .none
            guard case .failed = encryptionRead, !facts.account.isGuest, !status.isBusy else { return nil }
            return { [weak self] in self?.security?.reread() }
        case .confirmSecurity, .declineSecurity:
            guard let actions = securityActions, case .confirming = actions.state else { return nil }
            return shortcut == .confirmSecurity ? actions.confirm : actions.decline
        case .dismissSecurity:
            guard let actions = securityActions, case .finished = actions.state else { return nil }
            let status = EncryptionStatus(actions.state)
            guard !status.isBusy else { return nil }
            return actions.dismiss
        default:
            return encryptionShortcut(shortcut)
        }
    }

    /// Finds the currently offered encryption action. The row supplies its arguments and permissions.
    private func encryptionShortcut(_ shortcut: PrivacySettingsShortcut) -> (() -> Void)? {
        let status = securityActions.map { EncryptionStatus($0.state) } ?? .none
        guard !status.isBusy else { return nil }
        let overview = encryptionRead.overview
        var controls = EncryptionRows.messageKeys
        if !facts.account.isGuest, let overview {
            let backup = EncryptionRows.backup(overview)
            if shortcut == .toggleBackup {
                guard let toggle = backup.toggle, capabilities.offers(toggle.action.accountAction) else { return nil }
                return { [weak self] in self?.setKeyBackup(!toggle.isOn) }
            }
            controls += EncryptionRows.all(overview).flatMap { [$0.button, $0.link].compactMap { $0 } }
        }
        guard let control = controls.first(where: { matches($0, shortcut) }), capabilities.offers(control.accountAction) else { return nil }
        return { [weak self] in self?.runEncryptionControl(control) }
    }

    /// Whether the displayed control answers the selected configurable command.
    private func matches(_ control: EncryptionControl, _ shortcut: PrivacySettingsShortcut) -> Bool {
        switch (shortcut, control) {
        case (.setUpRecovery, .sheet(_, .setUpRecovery)), (.changeRecovery, .sheet(_, .changeRecoveryKey)),
             (.enterRecovery, .sheet(_, .enterRecovery)), (.repairRecovery, .sheet(_, .repair)),
             (.resetBackup, .sheet(_, .resetBackup)), (.exportKeys, .sheet(_, .exportKeys)),
             (.importKeys, .sheet(_, .importKeys)), (.createIdentity, .action(_, .bootstrapCrossSigning)),
             (.resetIdentity, .action(_, .resetIdentity)), (.verifyThisMac, .action(_, .startVerification)),
             (.verifyThisMac, .sheet(_, .verifyThisMac)),
             (.showKeptRecovery, .action(_, .showKeptRecoveryKey)):
            true
        default: false
        }
    }

    /// The facts shown.
    package var facts: PrivacyFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// The sheet the pane shows for the account, if any.
    package var sheet: PrivacySheet? {
        registrar.access(self, keyPath: \.sheet)
        return storedSheet
    }

    /// Shows `sheet`, or closes the one shown.
    package func showSheet(_ sheet: PrivacySheet?) {
        guard sheet != storedSheet else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.sheet) {
            storedSheet = sheet
        }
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

/// Attaches the transfer dialog for the current account and reports whether the account could present it.
package typealias PresentSettingsKeyTransfer = @MainActor (SheetWindow, NSWindow, @escaping @MainActor () -> Void) -> Bool

/// Settings › Privacy & Security (3.24.6): the Account pop-up with two or more accounts, Invitations, Blocked people and
/// the encryption card.
struct PrivacyPane: View {
    /// The pane's model.
    let model: PrivacyPaneModel
    /// The Account pop-up, when two or more accounts are signed in.
    let accountPicker: AnyView?
    /// The save and open panels of the key sheets.
    let chooser: any FileChoosing
    /// The account whose stored member data can identify blocked people.
    let avatars: (any RoomAvatarImages)?
    /// Attaches and tracks the key transfer through the account that owns it.
    let presentTransfer: PresentSettingsKeyTransfer?
    /// The sheet Verify This Mac's Use Recovery Key opens once Verify This Mac has gone, as one sheet replaces another.
    @State private var afterVerify: PrivacySheet?
    /// The Preferences window that the key transfer can temporarily replace.
    @State private var host = HostWindow()
    /// The replacement dialog while a key transfer is being filled in.
    @State private var transferDialog: SheetWindow?
    /// Keeps the replacement form at the same contrast as Preferences.
    @Environment(\.fabricContrast) private var contrast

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
            if let card = facts.blocked {
                let blocked = card.people
                PrefsSection(PrivacyCopy.blocked, description: PrivacyCopy.blockedDescription) {
                    PrefsListCard(
                        rows: blocked.map(\.userId), empty: card.line,
                        removal: PrefsRowRemoval(
                            title: "Unblock", label: { id in PrivacyCopy.unblock(id) }, action: { model.perform(.unblock($0)) }),
                        add: card == .loading ? nil : PrefsButton(PrivacyCopy.blockSomeone) { model.showSheet(.block("")) }
                    ) { id in
                        BlockedRow(person: blocked.first { $0.userId == id } ?? BlockedPerson(userId: id, name: nil), avatars: avatars)
                    }
                    .padding(.bottom, 8)
                    if card == .failed {
                        // The card already says the list could not be read; under it only Try Again, as the email and
                        // phone card does, so the sentence is never printed twice (C-77).
                        PrefsButtonRow([PrefsButton(AccountFormCopy.tryAgain) { model.perform(.readBlocked) }]).padding(.bottom, 8)
                    }
                    if let failure = facts.blockFailure {
                        PrefsErrorLine(failure.sentence, retry: failure.retry.map { action in { model.perform(action) } }).padding(.bottom, 8)
                    }
                }
                .padding(.bottom, 2)
                PrefsSectionDivider()
            }
            if guest {
                PrefsText(PrivacyCopy.guestLine, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    .focusable()
                    .accessibilityLabel(PrivacyCopy.guestLine)
                    .padding(.bottom, 12)
            }
            PrefsSection(PrivacyCopy.encryption) {
                EncryptionCard(model: model, guest: guest)
            }
        }
        .sheet(item: Binding(get: { inputSheet }, set: { if $0 == nil { model.showSheet(nil) } })) { shown in
            if let actions = model.securityActions {
                SecurityInputSheetView(sheet: shown, actions: actions, chooser: chooser) { model.showSheet(nil) }
            }
        }
        .readFormWindow(host)
        .onChange(of: transfer) { _, input in showTransfer(input) }
        .onDisappear { transferDialog?.close() }
        .sheet(isPresented: Binding(get: { Self.repair(of: model.sheet) != nil }, set: { if !$0 { model.showSheet(nil) } })) {
            if let offer = Self.repair(of: model.sheet), let actions = model.securityActions {
                RepairSheet(offer: offer, actions: actions) { model.showSheet(nil) }
            }
        }
        .sheet(
            isPresented: Binding(get: { Self.verifyChoices(of: model.sheet) != nil }, set: { if !$0 { model.showSheet(nil) } }),
            onDismiss: {
                if let next = afterVerify {
                    afterVerify = nil
                    model.showSheet(next)
                }
            }
        ) {
            if let choices = Self.verifyChoices(of: model.sheet) {
                VerifyThisMacSheet(choices: choices, close: { model.showSheet(nil) }) { choice in
                    switch choice {
                    case .anotherDevice:
                        model.showSheet(nil)
                        model.runEncryptionControl(.action(PrivacyCopy.verifyMac, .startVerification(.ownDevices)))
                    case .recoveryKey:
                        afterVerify = .encryption(.enterRecovery)
                        model.showSheet(nil)
                    case .resetIdentity:
                        model.showSheet(nil)
                        model.runEncryptionControl(.action(SecurityCopy.resetIdentity, .resetIdentity))
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.sheet == .encryption(.resetBackup) }, set: { if !$0 { model.showSheet(nil) } })) {
            if let actions = model.securityActions {
                ResetBackupSheet(actions: actions) { model.showSheet(nil) }
            }
        }
        .sheet(isPresented: Binding(get: { Self.blocking(in: model.sheet) != nil }, set: { if !$0 { model.showSheet(nil) } })) {
            BlockSheet(text: Binding(get: { Self.blocking(in: model.sheet) ?? "" }, set: { model.showSheet(.block($0)) })) { user in
                if let user {
                    model.perform(.block(user))
                }
                model.showSheet(nil)
            }
        }
    }

    /// The input sheet `sheet` presents, when it is one of the encryption card's other than a repair or the reset.
    private var inputSheet: SecurityInputSheet? {
        guard case .encryption(let opened) = model.sheet else {
            return nil
        }
        switch opened {
        case .repair, .resetBackup, .verifyThisMac: return nil
        case .exportKeys, .importKeys: return presentTransfer == nil ? opened.input : nil
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery: return opened.input
        }
    }

    /// The key transfer requested by the current pane.
    private var transfer: SecurityInputSheet? {
        guard presentTransfer != nil else { return nil }
        switch model.sheet {
        case .encryption(.exportKeys): return .exportKeys
        case .encryption(.importKeys): return .importKeys
        default: return nil
        }
    }

    /// Shows the key form in Preferences' place, then restores Preferences and its focused control.
    private func showTransfer(_ input: SecurityInputSheet?) {
        guard let input else {
            transferDialog?.close()
            return
        }
        guard transferDialog == nil, let presentTransfer, let parent = host.window, let actions = model.securityActions else { return }
        let form = SecurityInputSheetView(sheet: input, actions: actions, chooser: chooser) { [weak model] in
            model?.showSheet(nil)
        }
        let controller = NSHostingController(rootView: form.environment(\.fabricContrast, contrast))
        controller.title = SecurityInputSheet.title(of: input)
        controller.sizingOptions = []
        controller.safeAreaRegions = []
        let dialog = SheetWindow(contentViewController: controller)
        dialog.styleMask = [.titled, .fullSizeContentView]
        dialog.titlebarAppearsTransparent = true
        dialog.titleVisibility = .hidden
        dialog.isReleasedWhenClosed = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            dialog.standardWindowButton(button)?.isHidden = true
        }
        let size = controller.sizeThatFits(in: CGSize(width: SheetShellSize.standard.width, height: parent.frame.height))
        dialog.setContentSize(size)
        transferDialog = dialog
        let presented = presentTransfer(dialog, parent) {
            transferDialog = nil
            if transfer == input { model.showSheet(nil) }
        }
        if !presented {
            transferDialog = nil
            model.showSheet(nil)
        }
    }

    /// The ways on Verify This Mac offers, while `sheet` is that sheet.
    private static func verifyChoices(of sheet: PrivacySheet?) -> VerifyThisMacChoices? {
        guard case .encryption(.verifyThisMac(let choices)) = sheet else {
            return nil
        }
        return choices
    }

    /// The repair whose recovery key `sheet` asks for.
    private static func repair(of sheet: PrivacySheet?) -> SecurityRepairOffer? {
        guard case .encryption(.repair(let offer)) = sheet else {
            return nil
        }
        return offer
    }

    /// Block Someone's text, while `sheet` is that sheet.
    private static func blocking(in sheet: PrivacySheet?) -> String? {
        guard case .block(let text) = sheet else {
            return nil
        }
        return text
    }
}

/// A blocked person's row: the 28 pt monogram, the name and the user ID.
private struct BlockedRow: View {
    /// The person.
    let person: BlockedPerson
    /// Source for the blocked person's photo.
    let avatars: (any RoomAvatarImages)?

    /// The row.
    var body: some View {
        HStack(alignment: .top, spacing: FormSectionMetrics.breakGap) {
            SettingsPersonAvatar(user: try? UserId(person.userId), photo: nil, avatars: avatars)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ProfileIdentityLines.compactLabelGap) {
                if let name = person.name {
                    PrefsText(name, role: .prefsBody, colour: .fixed(.bodyText))
                }
                PrefsText(person.userId, role: person.name == nil ? .prefsBody : .prefsDescription,
                          colour: .fixed(person.name == nil ? .bodyText : .prefsDescriptionText))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
        .help(person.userId)
    }
}

/// The shared avatar view in a SwiftUI Settings row.
struct SettingsPersonAvatar: View {
    /// The person the row names.
    let user: UserId?
    /// The profile's known picture, when the row has one.
    let photo: MxcUri?
    /// The account's media source.
    let avatars: (any RoomAvatarImages)?

    /// Settings uses the same picture and request lifetime as an AppKit row.
    var body: some View {
        let size = PersonPictureSize.avatar(PersonPictureTokens.settingsRowSide)
        if let user {
            PersonPictureHost(person: PersonPictureInput(user: user, photo: photo), from: avatars, size: size, accessibility: .decorative)
        } else {
            PersonPictureHost(.unknown, size: size, unknownFill: FabricColor.color(.skeleton))
        }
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
        let user = BlockEntry.user(in: text)
        let cancel = { finish(nil) }
        let confirm = { finish(user?.rawValue) }
        FormSheet(PrivacyCopy.blockTitle, close: cancel, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.cancelBlock, perform: cancel),
            SheetShortcutAction(SearchCallFileShortcuts.confirmBlock, enabled: user != nil, perform: confirm),
        ]) {
            // A label over the field and the example under it, which stay while the person types, so the field always
            // says what it takes (A95).
            LabeledSheetField(PrivacyCopy.blockFieldLabel) {
                PrefsTextInput(PrivacyCopy.blockField, text: $text)
            }
            PrefsText(PrivacyCopy.blockHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            if let problem = BlockEntry.problem(in: text) {
                PrefsErrorLine(problem)
            }
        } footer: {
            Button(PrivacyCopy.cancel, action: cancel).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(PrivacyCopy.cancel)
            Button(PrivacyCopy.block, action: confirm).buttonStyle(PrefsButtonStyle(.destructive)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(PrivacyCopy.block).disabled(user == nil)
        }
    }
}

/// What Block Someone's field holds: a user ID Block can act on, or what is wrong with the text. Block is on only for a
/// text that parses as a user ID (spaces around it ignored), so it never closes having blocked no one.
package enum BlockEntry {
    /// The user ID `text` names, when it parses as one.
    package static func user(in text: String) -> UserId? {
        try? UserId(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The line under the field once what was typed cannot become a user ID: it names a server already, does not start
    /// with @, or holds a space (a person's name, A95); nil while empty, valid, or still being typed (`@sa`).
    package static func problem(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, user(in: trimmed) == nil,
            trimmed.contains(":") || !trimmed.hasPrefix("@") || trimmed.contains(where: \.isWhitespace)
        else {
            return nil
        }
        return PrivacyCopy.blockNotAUserID
    }
}

/// A control of an encryption-card row: a security action it starts, or the input sheet that collects what an action
/// needs first.
package enum EncryptionControl: Sendable, Equatable {
    /// Starts `action` (an action that loses something asks first in the status strip).
    case action(String, SecurityAction)
    /// Opens `sheet`.
    case sheet(String, EncryptionSheet)

    /// The control's title.
    package var title: String {
        switch self {
        case .action(let title, _), .sheet(let title, _): title
        }
    }

    /// The account action the control's work is, which decides whether the account is offered it.
    package var accountAction: AccountAction {
        switch self {
        case .action(_, let action): action.accountAction
        case .sheet(_, .exportKeys): .exportKeys
        case .sheet(_, .importKeys): .importKeys
        case .sheet(_, .setUpRecovery), .sheet(_, .changeRecoveryKey), .sheet(_, .enterRecovery), .sheet(_, .repair), .sheet(_, .resetBackup):
            .recoveryAndBackup
        case .sheet(_, .verifyThisMac): SecurityAction.startVerification(.ownDevices).accountAction
        }
    }
}

/// The input sheets the encryption card opens.
package enum EncryptionSheet: Sendable, Equatable {
    /// Set Up Recovery….
    case setUpRecovery
    /// Change Recovery Key….
    case changeRecoveryKey
    /// Enter Recovery Key….
    case enterRecovery
    /// The recovery key that completes the key storage's repair (EI 1.26).
    case repair(SecurityRepairOffer)
    /// Reset Key Backup…: the recovery key the new backup key is stored under, or going on without it.
    case resetBackup
    /// Export Keys….
    case exportKeys
    /// Import Keys….
    case importKeys
    /// Verify This Mac… (DESIGN 3.14.11): the ways on it offers.
    case verifyThisMac(VerifyThisMacChoices)

    /// The input sheet the pane presents; a repair's recovery key and the reset's are asked for by their own sheets, and
    /// Verify This Mac is a choice, not an input.
    var input: SecurityInputSheet? {
        switch self {
        case .setUpRecovery: .setUpRecovery
        case .changeRecoveryKey: .changeRecoveryKey
        case .enterRecovery, .repair: .enterRecovery
        case .resetBackup: .resetBackup
        case .exportKeys: .exportKeys
        case .importKeys: .importKeys
        case .verifyThisMac: nil
        }
    }
}

/// The Key backup row's checkbox: on while the verdict finds the backup on and trusted.
package struct EncryptionToggle: Sendable, Equatable {
    /// Whether the checkbox is on.
    package let isOn: Bool

    /// The action a click starts: turning the backup off or on.
    package var action: SecurityAction {
        isOn ? .disableBackup : .enableBackup
    }
}

/// What one row of the encryption card shows (3.24.6's row anatomy): one status line, with the progress mark while the
/// row says something is under way, at most one push button, a quiet link after it, and Key backup's checkbox.
package struct EncryptionRow: Sendable, Equatable {
    /// The status line.
    package let line: String
    /// Whether the line says something is under way, with the progress mark after it.
    package let busy: Bool
    /// The push button.
    package let button: EncryptionControl?
    /// The quiet link.
    package let link: EncryptionControl?
    /// Key backup's checkbox.
    package let toggle: EncryptionToggle?

    /// A row of its parts.
    package init(line: String, busy: Bool = false, button: EncryptionControl? = nil, link: EncryptionControl? = nil, toggle: EncryptionToggle? = nil) {
        self.line = line
        self.busy = busy
        self.button = button
        self.link = link
        self.toggle = toggle
    }

    /// Whether the row's button or link opens `sheet`.
    package func offers(_ sheet: EncryptionSheet) -> Bool {
        [button, link].contains { control in
            if case .sheet(_, let opened) = control { opened == sheet } else { false }
        }
    }

    /// The row without its button or link that opens `sheet`.
    package func without(_ sheet: EncryptionSheet) -> EncryptionRow {
        let kept = { (control: EncryptionControl?) -> EncryptionControl? in
            if case .sheet(_, let opened) = control, opened == sheet { nil } else { control }
        }
        return EncryptionRow(line: line, busy: busy, button: kept(button), link: kept(link), toggle: toggle)
    }
}

/// The encryption card's rows from the account's security overview (EI 1.23, 1.26): This Mac from the identity state
/// and its verifiers, Recovery from secret storage and the key storage verdict's one repair, Key backup from the
/// verdict. Nothing is offered that the state cannot use: Verify This Mac… only while another device can verify, the
/// recovery key in its place when recovery is set up, and nothing on This Mac while this Mac publishes its identity.
package enum EncryptionRows {
    /// This Mac's, Recovery's and Key backup's rows, in that order, each way on offered once: Enter Recovery Key… stays
    /// on the first row that offers it and the later rows draw it no more, so one state never shows it two or three
    /// times (C-233).
    package static func all(_ overview: SecurityOverview?) -> [EncryptionRow] {
        var offered = false
        return [thisMac(overview), recovery(overview), backup(overview)].map { row in
            let kept = offered ? row.without(.enterRecovery) : row
            offered = offered || row.offers(.enterRecovery)
            return kept
        }
    }

    /// This Mac's row. While this Mac publishes an identity it has not confirmed (the silent bootstrap after sign-in), the
    /// row says the identity is being set up, with the progress mark and no control (row K11): Create Identity would only
    /// wait for it, and what the identity state reads meanwhile is about to change. Past the bound
    /// (`IdentityPublishing.overdue`) the row shows the identity state as it reads, with its control. While that setup
    /// waits for the person's password or single sign-on (`IdentityPublishing.waitingForYou`), the row says so, with
    /// Continue… when Fabric can answer what the server asks.
    package static func thisMac(_ overview: SecurityOverview?) -> EncryptionRow {
        guard let overview else {
            return EncryptionRow(line: SecurityPaneCopy.loading)
        }
        if overview.identityPublishing == .publishing {
            return EncryptionRow(line: SecurityPaneCopy.settingUpIdentity, busy: true)
        }
        if case .waitingForYou(let answerable) = overview.identityPublishing {
            // The setup started after sign-in waits for the password or single sign-on the server asked for: Continue…
            // answers it (Create Identity's action, which follows the waiting setup), offered only when Fabric can.
            guard answerable else {
                return EncryptionRow(line: PrivacyCopy.identitySetupNeedsUnsupported)
            }
            return EncryptionRow(line: PrivacyCopy.identitySetupNeedsYou, button: .action(PrivacyCopy.continueIdentitySetup, .bootstrapCrossSigning))
        }
        let reset = EncryptionControl.action(SecurityCopy.resetIdentity, .resetIdentity)
        switch overview.identity {
        case .loading:
            return EncryptionRow(line: SecurityPaneCopy.loading)
        case .noIdentity:
            return EncryptionRow(line: SecurityPaneCopy.noIdentity, button: .action(SecurityPaneCopy.createIdentity, .bootstrapCrossSigning))
        case .verified:
            return EncryptionRow(line: PrivacyCopy.macVerified, link: reset)
        case .identityChanged:
            return EncryptionRow(line: SecurityPaneCopy.identityChanged, button: .action(SecurityPaneCopy.acknowledge, .acknowledgeIdentityChange))
        case .thisDeviceUnverified(let options):
            if !options.verifiers.isEmpty {
                // Verify This Mac… asks how first (DESIGN 3.14.11): another device, or the recovery key where there is one;
                // nothing is requested from the other devices before the person chooses them (C-231).
                let recovery = if case .loaded(.configured) = overview.recovery { true } else { false }
                let choices = VerifyThisMacChoices(anotherDevice: true, recoveryKey: recovery)
                return EncryptionRow(line: PrivacyCopy.macUnverified, button: .sheet(PrivacyCopy.verifyMac, .verifyThisMac(choices)), link: reset)
            }
            if case .loaded(.configured) = overview.recovery {
                return EncryptionRow(line: PrivacyCopy.macUnverifiedUseRecovery, button: .sheet(SecurityCopy.enterRecovery, .enterRecovery), link: reset)
            }
            return EncryptionRow(line: PrivacyCopy.macUnverifiedNoVerifier, link: reset)
        }
    }

    /// Recovery's row, with the key storage's repair when it has one.
    package static func recovery(_ overview: SecurityOverview?) -> EncryptionRow {
        guard let overview, case .loaded(let setup) = overview.recovery else {
            return EncryptionRow(line: SecurityPaneCopy.recoveryLoading)
        }
        let setUp = EncryptionRow(line: SecurityPaneCopy.recoveryMissing, button: .sheet(PrivacyCopy.setUpRecovery, .setUpRecovery))
        guard case .configured = setup else {
            return setUp
        }
        if overview.recoveryKeyNotSaved {
            return EncryptionRow(line: PrivacyCopy.recoveryKeyNotSaved, button: .action(PrivacyCopy.showRecoveryKey, .showKeptRecoveryKey))
        }
        let offer = SecurityRepairOffer(overview.keyStorage.repair)
        switch offer {
        case .setUpRecovery:
            return setUp
        case .storeHeldSecrets, .reencryptUnderDefault:
            return EncryptionRow(line: PrivacyCopy.recoveryIncomplete, button: .sheet(SecurityCopy.enterRecovery, .repair(offer)))
        case .removeOtherCopies(let secret, let keys):
            return EncryptionRow(line: PrivacyCopy.recoveryOtherCopies, button: .action(PrivacyCopy.removeOldCopies, .removeOtherCopies(secret, keys)))
        case .notYetAvailable:
            return EncryptionRow(line: PrivacyCopy.recoveryFinishing)
        case .nothing, .waitForData, .enterRecoveryOrResetBackup, .verifyThisDevice:
            // Change Recovery Key… writes the account's secrets with this Mac's own keys, so only a verified Mac whose keys
            // are the published ones offers it; elsewhere (keys that no longer match after a reset on another device, a
            // Mac not verified yet) it could only fail, and Enter Recovery Key… is the way on.
            guard overview.identity == .verified, offer != .verifyThisDevice else {
                return EncryptionRow(line: SecurityPaneCopy.recoveryConfigured, link: .sheet(SecurityCopy.enterRecovery, .enterRecovery))
            }
            return EncryptionRow(
                line: SecurityPaneCopy.recoveryConfigured, button: .sheet(SecurityCopy.changeRecoveryKey, .changeRecoveryKey),
                link: .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        }
    }

    /// Key backup's row from the verdict and whether the server holds a backup: the checkbox on only while a backup
    /// exists and is trusted (a click turns it off); off while it is turned off or the server has none (a click turns it
    /// on, which creates one); the recovery key and Reset Key Backup… while this Mac cannot use the backup. With recovery
    /// set up, Reset Key Backup… asks for the recovery key first, so the new backup key is stored under it (EI 1.27); the
    /// user may go on without it, and the recovery row then asks for the key until it is entered.
    package static func backup(_ overview: SecurityOverview?) -> EncryptionRow {
        guard let overview else {
            return EncryptionRow(line: PrivacyCopy.backupLoading)
        }
        switch overview.keyStorage {
        case .loading:
            return EncryptionRow(line: PrivacyCopy.backupLoading)
        case .consistent:
            switch overview.serverBackup {
            case .notRead: return EncryptionRow(line: PrivacyCopy.backupLoading)
            case .absent: return EncryptionRow(line: PrivacyCopy.backupOff, toggle: EncryptionToggle(isOn: false))
            case .present: return EncryptionRow(line: onLine(overview.backup.activity), toggle: EncryptionToggle(isOn: true))
            }
        case .backupDisabledByPreference:
            let line = overview.backup.choice == .disabled(.anotherDevice) ? PrivacyCopy.backupOffElsewhere : PrivacyCopy.backupOff
            return EncryptionRow(line: line, toggle: EncryptionToggle(isOn: false))
        case .backupUntrusted, .backupKeyMismatchesBackupVersion, .backupKeyNotHeld:
            return EncryptionRow(line: PrivacyCopy.backupUnreadable, button: .sheet(SecurityCopy.enterRecovery, .enterRecovery), link: resetBackup(overview))
        case .secretEncryptedWithNonDefaultKey(.megolmBackupV1, _):
            return EncryptionRow(line: PrivacyCopy.backupUnderOlderKey, link: resetBackup(overview))
        case .noSecretStorage:
            return EncryptionRow(line: PrivacyCopy.backupNeedsRecovery)
        case .secretEncryptedWithNonDefaultKey, .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage, .publicKeysNotPublished,
            .privateKeysMismatchPublished, .secretAlsoEncryptedUnderOtherKeys:
            return EncryptionRow(line: PrivacyCopy.backupWaits)
        }
    }

    /// The line of a backup that is on: how many keys are still on their way, or that they are backed up.
    private static func onLine(_ activity: KeyBackupActivity) -> String {
        switch activity {
        case .backingUp(let remaining) where remaining > 0: PrivacyCopy.backingUp(remaining)
        case .backingUp, .upToDate, .notBackingUp: PrivacyCopy.backupOn
        }
    }

    /// Reset Key Backup…: its sheet, which asks for the recovery key first, while recovery is set up; the reset without
    /// the key otherwise.
    private static func resetBackup(_ overview: SecurityOverview) -> EncryptionControl {
        overview.recovery == .loaded(.configured) ? .sheet(SecurityCopy.resetBackup, .resetBackup) : .action(SecurityCopy.resetBackup, .resetBackup(nil))
    }

    /// Message keys' row: Export Keys… and Import Keys….
    package static let messageKeys = [EncryptionControl.sheet(PrivacyCopy.exportKeys, .exportKeys), .sheet(PrivacyCopy.importKeys, .importKeys)]
}

/// Where the encryption card's read stands. A failed refresh keeps its last values and makes the failure visible.
package enum EncryptionRead: Equatable {
    /// The first read has not answered.
    case loading
    /// The overview to show.
    case read(SecurityOverview)
    /// The new read failed, and the last values remain available.
    case retained(SecurityOverview)
    /// The first read failed.
    case failed

    /// The state of `content`; no model reads as loading.
    package init(_ content: SecurityContent?) {
        switch content {
        case .loaded(let overview): self = .read(overview)
        case .failedKeeping(let overview, _): self = .retained(overview)
        case .failed: self = .failed
        case .loading, nil: self = .loading
        }
    }

    /// The overview, once read.
    package var overview: SecurityOverview? {
        switch self {
        case .read(let overview), .retained(let overview): overview
        case .loading, .failed: nil
        }
    }

    /// The warning before the available sections.
    package var warning: String? {
        switch self {
        case .retained: PrivacyCopy.encryptionRetained
        case .failed: PrivacyCopy.encryptionUnreadable
        case .loading, .read: nil
        }
    }
}

/// The encryption card's status strip (EI E7): what a destructive action loses while it waits for the user, the spinner
/// while one runs, and how it ended, also when it was refused or failed, until the user dismisses it.
package enum EncryptionStatus: Sendable, Equatable {
    /// Nothing to say.
    case none
    /// `action` waits for confirmation; its title and what it loses.
    case confirming(title: String, consequences: [String])
    /// An action runs.
    case running
    /// An action ended: the sentence, whether it worked, a recovery key made for the user, shown once, and the action it
    /// offers next (`SecurityActionState.followUp`: the backup reset accepting the loss the server counted).
    case finished(sentence: String, succeeded: Bool, recoveryKey: String?, followUp: SecurityAction?)

    /// The strip of `state`; `recoveryMissing` says the account has no recovery yet (its confirmations then never ask
    /// for a recovery key the user does not have).
    package init(_ state: SecurityActionState, recoveryMissing: Bool = false) {
        switch state {
        case .idle:
            self = .none
        case .confirming(let action):
            self = .confirming(
                title: SecurityCopy.confirmationTitle(action), consequences: action.consequences.map { SecurityCopy.consequence($0, recoveryMissing: recoveryMissing) })
        case .running:
            self = .running
        case .finished(_, let result):
            let key: String? =
                switch result {
                case .completed(.recoveryKeyCreated(.some(let key))), .completed(.keptRecoveryKey(let key)): key.revealForRecovery()
                default: nil
                }
            self = .finished(sentence: SecurityCopy.result(result), succeeded: result.succeeded, recoveryKey: key, followUp: state.followUp)
        }
    }

    /// Whether the card's controls wait: an action waits for confirmation or runs, or a recovery key made for the user
    /// is shown, which the next action would wipe before the user wrote it down (Done takes it away).
    package var isBusy: Bool {
        switch self {
        case .confirming, .running: true
        case .finished(_, _, let recoveryKey, _): recoveryKey != nil
        case .none: false
        }
    }
}

/// The encryption section's groups (3.24.6): This Mac, Recovery, Key backup, Message keys and Send message keys to,
/// each its title in `prefsLabel` over its line, button and link, as wide as the measure and `groupGap` apart, with no
/// box, border or rule between them, as Slack runs the groups of one Preferences section (`preferences/003`; Slack's
/// panes never draw cards); a guest's holds Message keys and Send message keys to. The status strip above them shows
/// the one running action.
package struct EncryptionCard: View {
    /// The pane's model.
    let model: PrivacyPaneModel
    /// Whether the chosen account is a guest.
    let guest: Bool

    /// The encryption controls for an account use the pane's action and sheet state.
    package init(model: PrivacyPaneModel, guest: Bool) {
        self.model = model
        self.guest = guest
    }

    /// The status that locks the controls while the account needs an answer.
    package var status: EncryptionStatus {
        let recoveryMissing = model.encryptionRead.overview?.recovery == .loaded(.notConfigured)
        return model.securityActions.map { EncryptionStatus($0.state, recoveryMissing: recoveryMissing) } ?? .none
    }

    /// Whether the strip belongs under Message keys: a key export or import that runs or ended shows its spinner and
    /// result in that group, not above the whole card (C-238).
    static func stripsInMessageKeys(_ state: SecurityActionState?) -> Bool {
        switch state {
        case .running(let action), .finished(let action, _):
            switch action {
            case .exportKeys, .importKeys: true
            default: false
            }
        default: false
        }
    }

    /// Whether `state` ended because the server or Fabric refused what the person entered, before anything changed: that
    /// keeps the input-error ink, while a failure after acceptance uses the notice line (C-238).
    static func rejectedInput(_ state: SecurityActionState) -> Bool {
        if case .finished(_, let result) = state, case .refused = result.normalised { true } else { false }
    }

    /// The strip and the card.
    package var body: some View {
        let status = self.status
        VStack(alignment: .leading, spacing: 0) {
            if let actions = model.securityActions, !Self.stripsInMessageKeys(actions.state) {
                EncryptionStatusStrip(status: status, actions: actions)
            }
            card.disabled(status.isBusy)
        }
    }

    /// The groups.
    private var card: some View {
        let read = model.encryptionRead
        let overview = read.overview
        return FormGroupList {
            if !guest {
                if let warning = read.warning {
                    PrefsErrorLine(warning, retry: { model.security?.reread() })
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if read != .failed {
                    let rows = EncryptionRows.all(overview)
                    row(PrivacyCopy.thisMac, rows[0])
                    row(PrivacyCopy.recovery, rows[1])
                    row(PrivacyCopy.keyBackup, rows[2])
                }
            }
            LabeledFormGroup {
                PrefsText(PrivacyCopy.messageKeys, role: .prefsLabel, colour: .fixed(.bodyText))
            } content: {
                HStack(spacing: PrefsButtonRow.spacing) {
                    ForEach(EncryptionRows.messageKeys, id: \.title) { EncryptionGroupRow.button($0, availability: availability, run: run) }
                }
                .padding(.top, PrefsStatusLine.buttonGap - LabeledFormGroupMetrics.titleGap)
                if let actions = model.securityActions, Self.stripsInMessageKeys(actions.state) {
                    EncryptionStatusStrip(status: status, actions: actions)
                }
            }
            if let policy = model.facts.sharingPolicy {
                // The title over the pop-up, as the other groups put their title over their controls: the widest
                // choice, every device, needs about 378 pt, which leaves the title no room beside it in the measure.
                LabeledFormGroup {
                    PrefsText(PrivacyCopy.sendKeysTo, role: .prefsLabel, colour: .fixed(.bodyText))
                } content: {
                    PopUpButton(
                        items: PrivacyCopy.sharingPolicies.map(\.title),
                        selection: Binding(
                            get: { PrivacyCopy.sharingPolicies.firstIndex { $0.policy == policy } ?? 0 },
                            set: { model.perform(.sharingPolicy(PrivacyCopy.sharingPolicies[$0].policy)) })
                    )
                    .fixedSize().accessibilityLabel(PrivacyCopy.sendKeysTo)
                    PrefsText(
                        (policy == .allDevices ? PrivacyCopy.sendKeysEveryoneHelp : PrivacyCopy.sendKeysHelp) + " " + PrivacyCopy.sendKeysWidening,
                        role: .prefsHelp, colour: .fixed(.metaText))
                }
            }
        }
    }

    /// Fits one of the available security groups using the account's actions.
    private func row(_ title: String, _ content: EncryptionRow) -> some View {
        EncryptionGroupRow(title, content: content, toggle: model.setKeyBackup, availability: availability, run: run)
    }

    /// Carries out `control`.
    private func run(_ control: EncryptionControl) {
        model.runEncryptionControl(control)
    }

    /// Whether the account is offered `action`.
    private func availability(of action: AccountAction) -> ActionAvailability {
        model.capabilities.availability(of: action)
    }

}

/// One of the security pane's live status groups. The pane supplies what the account can do.
package struct EncryptionGroupRow: View {
    /// The group's visible title.
    private let title: String
    /// The status line and its available controls.
    private let content: EncryptionRow
    /// Turns key backup on or off through the pane's model.
    private let toggle: (Bool) -> Void
    /// The account can explain when a control is disabled.
    private let availability: (AccountAction) -> ActionAvailability
    /// Routes a button or link.
    private let run: (EncryptionControl) -> Void

    /// Displays the supplied facts and actions in the measured group.
    package init(
        _ title: String, content: EncryptionRow, toggle: @escaping (Bool) -> Void,
        availability: @escaping (AccountAction) -> ActionAvailability, run: @escaping (EncryptionControl) -> Void
    ) {
        self.title = title
        self.content = content
        self.toggle = toggle
        self.availability = availability
        self.run = run
    }

    /// The row's status, actions and link follow the title.
    package var body: some View {
        LabeledFormGroup {
            PrefsText(title, role: .prefsLabel, colour: .fixed(.bodyText))
        } content: {
            if let backup = content.toggle {
                PrefsCheckboxRow(PrivacyCopy.backUpKeys, help: content.line, isOn: Binding(get: { backup.isOn }, set: toggle))
                    .help(content.line)
                    .gated(availability(.recoveryAndBackup), .recoveryAndBackup)
            } else {
                VStack(alignment: .leading, spacing: PrefsStatusLine.buttonGap) {
                    if content.busy {
                        HStack(spacing: PrefsButtonRow.spacing) {
                            PrefsText(content.line, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                            SlackSpinner()
                        }
                    } else {
                        PrefsText(content.line, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    }
                    if let button = content.button {
                        Self.button(button, availability: availability, run: run)
                    }
                }
            }
            if let link = content.link {
                PrefsQuietLink(link.title) { run(link) }.gated(availability(link.accountAction), link.accountAction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    /// One security action as the shared inline button row, disabled with the account's reason or left out when the
    /// account cannot take it.
    static func button(
        _ control: EncryptionControl, availability: (AccountAction) -> ActionAvailability, run: @escaping (EncryptionControl) -> Void
    ) -> some View {
        PrefsButtonRow([PrefsButton(control.title, reach: .others) { run(control) }], standalone: false)
            .gated(availability(control.accountAction), control.accountAction)
    }
}

/// What the strip says under a recovery key after Save to File…: first run's words for a verified save or a failure,
/// nothing before a save or after a cancelled panel.
enum RecoveryKeySaveWords {
    /// The line after `outcome`.
    static func line(after outcome: RecoveryKeySave?) -> String? {
        switch outcome {
        case .saved(let name): SetupCopy.recoveryKeySaved(to: name)
        case .failed(let name): SetupCopy.recoveryKeyNotSaved(to: name)
        case .cancelled, nil: nil
        }
    }

    /// Whether `outcome` is a failed save, said in the error colour.
    static func failed(_ outcome: RecoveryKeySave?) -> Bool {
        if case .failed = outcome { true } else { false }
    }
}

/// The status strip above the encryption card: the confirmation with what the action loses and Cancel and Continue,
/// "Working…" with Slack's spinner, or the result with Done.
struct EncryptionStatusStrip: View {
    /// What the strip says.
    let status: EncryptionStatus
    /// The running action's model.
    let actions: SecurityActionModel
    /// How the last Save to File… of the shown key ended.
    @State private var saved: RecoveryKeySave?

    /// The strip, nothing while idle.
    var body: some View {
        switch status {
        case .none:
            EmptyView()
        case .confirming(let title, let consequences):
            FormSectionBody(.status) {
                PrefsText(title, role: .prefsLabel, colour: .fixed(.bodyText))
                ForEach(consequences, id: \.self) { PrefsText($0, role: .prefsHelp, colour: .fixed(.metaText)) }
                PrefsButtonRow([PrefsButton(SecurityCopy.decline) { actions.decline() }, PrefsButton(SecurityCopy.confirm, reach: .others) { actions.confirm() }])
                    .padding(.top, FormSectionBody<EmptyView>.actionTop)
            }
        case .running:
            FormSectionBody(.status) {
                FormFeedbackLine(.progress) {
                    SlackSpinner(side: FormFeedbackStyle.progressSide)
                } words: {
                    PrefsText(SecurityCopy.working, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                } action: {
                    EmptyView()
                }
            }
        case .finished(let sentence, let succeeded, let key, let followUp):
            FormSectionBody(.status) {
                // A refused entry (a wrong passphrase) keeps the input-error ink; an operation that failed after it was
                // accepted says so in the shared notice line (C-238).
                if succeeded || EncryptionCard.rejectedInput(actions.state) {
                    PrefsText(sentence, role: .prefsDescription, colour: .fixed(succeeded ? .metaText : .inputError))
                } else {
                    PrefsErrorLine(sentence)
                }
                if let key {
                    PrefsText(SecurityCopy.recoveryKeyOnce, role: .prefsHelp, colour: .fixed(.metaText))
                    RecoveryKeyCard(key: key, label: SetupCopy.recoveryKeyLabel) { appearance, increased in
                        RecoveryKeyPalette.palette(in: appearance, contrast: increased ? .increased : .standard)
                    }
                    // Copy and Save to File…, as first run offers them, with the save's verified result (C-235).
                    PrefsButtonRow([
                        PrefsButton(SecurityCopy.copyRecoveryKey) { actions.copySecret(key) },
                        PrefsButton(SetupCopy.saveKey) { actions.saveSecret(key) { saved = $0 } },
                    ])
                    if let line = RecoveryKeySaveWords.line(after: saved) {
                        PrefsText(line, role: .prefsHelp, colour: .fixed(RecoveryKeySaveWords.failed(saved) ? .inputError : .metaText))
                    }
                    RecoveryKeyConfirmation(key: key, actions: actions)
                } else if let followUp {
                    PrefsButtonRow([PrefsButton(SecurityCopy.done) { actions.dismiss() }, PrefsButton(SecurityCopy.resetAnyway, reach: .others) { actions.begin(followUp) }])
                        .modifier(StripActionsPlacement())
                } else {
                    PrefsButtonRow([PrefsButton(SecurityCopy.done) { actions.dismiss() }]).modifier(StripActionsPlacement())
                }
            }
        }
    }
}

extension RecoveryEntry {
    /// What the person typed: a recovery key when it looks like one (groups of letters and digits), otherwise a
    /// passphrase, as the Enter Recovery Key sheet reads it.
    fileprivate static func typed(_ text: String) -> RecoveryEntry {
        let compact = text.filter { !$0.isWhitespace }
        let looksLikeKey = compact.count >= 48 && compact.allSatisfy { $0.isLetter || $0.isNumber }
        return looksLikeKey ? .recoveryKey(RecoveryKeyText(text)) : .passphrase(Passphrase(text))
    }
}

/// Under a recovery key the strip shows: the field for its last group under its label, and I Saved It, on only once the field holds that
/// group, which tells this Mac to forget the key it kept; Later leaves it kept, and the reminders go on (DESIGN 3.24.6).
struct RecoveryKeyConfirmation: View {
    /// The key shown.
    let key: String
    /// The running action's model.
    let actions: SecurityActionModel
    /// What the person typed.
    @State private var typed = ""
    /// Whether the strip is in a sheet's body, which ends at its own padding.
    @Environment(\.isInSheetBody) private var inSheet

    /// The field and the two buttons.
    var body: some View {
        FormSectionBody(.confirmation) {
            // The label is drawn above the field, not only spoken: an unlabelled box under Copy and Save to File… said
            // nothing of what to type (C-236).
            LabeledSheetField(
                SecurityCopy.recoveryKeyLastGroup,
                validation: RecoveryKeyLastGroup.isWrong(typed, key: key) ? PrefsErrorLine(SecurityCopy.recoveryKeyGroupWrong) : nil
            ) {
                PrefsFillableInput(SecurityCopy.recoveryKeyLastGroup, text: $typed)
            }
            HStack(spacing: PrefsButtonRow.spacing) {
                Button(SecurityCopy.later) { actions.dismiss() }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(SecurityCopy.later)
                Button(SecurityCopy.recoveryKeySaved) { actions.begin(.confirmRecoveryKeySaved(RecoveryKeyText(key))) }
                    .buttonStyle(PrefsButtonStyle(.primary)).fixedSize().accessibilityLabel(SecurityCopy.recoveryKeySaved)
                    .disabled(!RecoveryKeyLastGroup.matches(typed, key: key))
            }
            .modifier(StripActionsPlacement())
            .padding(.top, FormSectionBody<EmptyView>.actionTop)
            .padding(.bottom, inSheet ? 0 : FormSectionBody<EmptyView>.confirmationBottom)
        }
    }
}

/// Where the strip's closing actions sit: at the trailing edge in a sheet, where every sheet of the app puts its buttons
/// (N28M-23: Later and I Saved It sat at the left of the Your recovery key sheet), at the leading edge under a Settings
/// section, as its rows' buttons do.
struct StripActionsPlacement: ViewModifier {
    /// Whether the strip is in a sheet's body.
    @Environment(\.isInSheetBody) private var inSheet

    /// The actions at their edge.
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: inSheet ? .trailing : .leading)
    }
}

/// The last group of a recovery key as shown (groups of four after a space), which the person types to confirm they
/// saved the key: first run's Keep Your Messages Safe and the encryption strip read it the same way.
package enum RecoveryKeyLastGroup {
    /// The key's last group; empty for an empty key.
    package static func of(_ key: String) -> String {
        key.split(separator: " ").last.map(String.init) ?? ""
    }

    /// Whether `typed` is `key`'s last group, spaces around it ignored.
    package static func matches(_ typed: String, key: String) -> Bool {
        let group = of(key)
        return !group.isEmpty && typed.trimmingCharacters(in: .whitespaces) == group
    }

    /// Whether `typed` is a whole group that is not `key`'s last one: said under the field, while a group still being
    /// typed says nothing (C-236).
    package static func isWrong(_ typed: String, key: String) -> Bool {
        let group = of(key)
        let entry = typed.trimmingCharacters(in: .whitespaces)
        return !group.isEmpty && entry.count >= group.count && entry != group
    }
}

/// The sheet that asks for the recovery key a key storage repair needs (EI 1.26), and for a re-encryption the older key a
/// secret this Mac does not hold is stored under, then starts the repair's action.
struct RepairSheet: View {
    /// The repair.
    let offer: SecurityRepairOffer
    /// The running action's model.
    let actions: SecurityActionModel
    /// Closes the sheet.
    let close: () -> Void
    /// The typed key or passphrase.
    @State private var secret = ""
    /// The older key or passphrase, for a re-encryption that may need it.
    @State private var older = ""

    /// The sheet.
    var body: some View {
        let repair = Self.action(of: offer, typed: secret, older: older, busy: actions.isBusy)
        let confirm = {
            if let repair { actions.begin(repair) }
            close()
        }
        FormSheet(SecurityCopy.enterRecovery, close: close, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.cancelRecoveryRepair, perform: close),
            SheetShortcutAction(SearchCallFileShortcuts.continueRecoveryRepair, enabled: repair != nil, perform: confirm),
        ]) {
            PrefsSecureInput(SecurityCopy.recoveryKeyField, text: $secret)
            if case .reencryptUnderDefault = offer {
                PrefsSecureInput(SecurityCopy.olderRecoveryKeyField, text: $older)
                PrefsText(SecurityCopy.olderRecoveryKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
        } footer: {
            Button(SecurityCopy.decline) { close() }.buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(SecurityCopy.decline)
            Button(SecurityCopy.confirm, action: confirm)
                .buttonStyle(PrefsButtonStyle(.primary)).fixedSize().keyboardShortcut(.defaultAction).accessibilityLabel(SecurityCopy.confirm)
                .disabled(repair == nil).firstClick(.others)
        }
    }

    /// What Continue starts: the repair with what the user typed; nothing (Continue drawn disabled) while the key is
    /// empty or another action runs, waits for its confirmation or shows a recovery key, when `begin` would drop it and
    /// the press would close the sheet having done nothing.
    static func action(of offer: SecurityRepairOffer, typed secret: String, older: String, busy: Bool) -> SecurityAction? {
        busy ? nil : action(of: offer, typed: secret, older: older)
    }

    /// The repair `offer` runs with what the user typed: the current key, and the older one when typed (a re-encryption
    /// obtains the secret this Mac lacks with it); nil while the current key is empty.
    static func action(of offer: SecurityRepairOffer, typed secret: String, older: String) -> SecurityAction? {
        guard !secret.isEmpty else {
            return nil
        }
        return offer.actions(recovery: RecoveryEntry.typed(secret), otherKey: older.isEmpty ? nil : RecoveryEntry.typed(older), choice: nil).first
    }
}

/// Reset Key Backup…'s sheet (EI 1.27): the recovery key or passphrase the new backup key is stored under, so the user's
/// other devices can open the new backup, or going on without it, when only this Mac holds the new key until the user
/// enters the recovery key. Either way the reset then waits in the status strip for the user's consent.
struct ResetBackupSheet: View {
    /// The running action's model.
    let actions: SecurityActionModel
    /// Closes the sheet.
    let close: () -> Void
    /// The typed key or passphrase.
    @State private var secret = ""

    /// The sheet.
    var body: some View {
        let withoutKey = Self.action(typed: secret, withoutKey: true, busy: actions.isBusy)
        let withKey = Self.action(typed: secret, withoutKey: false, busy: actions.isBusy)
        FormSheet(SecurityPaneCopy.resetBackupTitle, close: close, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.cancelBackupReset, perform: close),
            SheetShortcutAction(SearchCallFileShortcuts.resetBackupWithoutKey, enabled: withoutKey != nil) { start(withoutKey) },
            SheetShortcutAction(SearchCallFileShortcuts.resetBackupWithKey, enabled: withKey != nil) { start(withKey) },
        ]) {
            LabeledSheetField(SecurityCopy.recoveryKeyField, secure: $secret, content: .password)
            PrefsText(SecurityCopy.resetBackupKeyHelp, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        } footer: {
            Button(SecurityCopy.decline) { close() }.buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(SecurityCopy.decline)
            Button(SecurityCopy.resetWithoutKey) { start(withoutKey) }
                .buttonStyle(PrefsButtonStyle()).firstClick(.others).fixedSize().accessibilityLabel(SecurityCopy.resetWithoutKey)
                .disabled(withoutKey == nil)
            Button(SecurityCopy.confirm) { start(withKey) }
                .buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize().keyboardShortcut(.defaultAction).accessibilityLabel(SecurityCopy.confirm)
                .disabled(withKey == nil)
        }
    }

    /// What a button of the sheet starts; nothing (the button drawn disabled) while another action runs, waits for its
    /// confirmation or shows a recovery key, when `begin` would drop it and the press would close the sheet having done
    /// nothing.
    static func action(typed secret: String, withoutKey: Bool, busy: Bool) -> SecurityAction? {
        busy ? nil : action(typed: secret, withoutKey: withoutKey)
    }

    /// The reset the sheet starts: with what the user typed (a recovery key when it looks like one, otherwise a
    /// passphrase), or without the recovery key when the user goes on without it; nil while Continue has no key.
    static func action(typed secret: String, withoutKey: Bool) -> SecurityAction? {
        if withoutKey {
            return .resetBackup(nil)
        }
        return secret.isEmpty ? nil : .resetBackup(RecoveryEntry.typed(secret))
    }

    /// Starts `action` and closes the sheet.
    private func start(_ action: SecurityAction?) {
        if let action {
            actions.begin(action)
        }
        close()
    }
}

extension SettingsPaneViews {
    /// Privacy & Security for the chosen account, with the Account pop-up when two or more accounts are signed in.
    package static func privacy(
        _ model: PrivacyPaneModel, settings: SettingsModel, chooser: any FileChoosing, avatars: (any RoomAvatarImages)? = nil,
        presentTransfer: PresentSettingsKeyTransfer? = nil
    ) -> AnyView {
        AnyView(PrivacyPane(
            model: model, accountPicker: settings.showsAccountPopUp ? AnyView(SettingsAccountPopUp(model: settings)) : nil, chooser: chooser, avatars: avatars,
            presentTransfer: presentTransfer))
    }
}
