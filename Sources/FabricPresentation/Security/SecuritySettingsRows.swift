package import FabricCore
package import FabricE2EE
internal import FabricProtocol

/// The This Mac row of Settings › Privacy & Security's encryption card (DESIGN.md 3.24.6, 3.14.11, 3.14.15): one status
/// sentence for this Mac's standing in its account's identity, at most one button, and quiet links after it. Every way
/// out of a state stays on the row: an unverified Mac offers verification with another device only when one can verify
/// it (`VerificationOptions.verifiers`), the recovery key whenever secret storage exists, and Reset Identity… always,
/// for the user who lost the recovery key and every other device; a changed own identity offers Accept New Identity, the
/// way out its banner sends the user here for.
///
/// ```swift
/// let row = ThisMacRowContent(overview.identity)
/// if row.button == .verifyWithAnotherDevice { requestVerification() }
/// ```
nonisolated package struct ThisMacRowContent: Sendable, Equatable {
    /// The status sentence, ending with a period.
    package let sentence: String
    /// The row's one button, when its state calls for one.
    package let button: ThisMacAction?
    /// The quiet links after the button, in Tab order.
    package let links: [ThisMacAction]
    /// Whether the row's controls wait (the first read has not finished).
    package let isLoading: Bool

    /// The row for `state`.
    package init(_ state: OwnIdentityState) {
        switch state {
        case .loading:
            self.init(SecurityRowCopy.thisMacLoading, button: nil, links: [], isLoading: true)
        case .noIdentity:
            self.init(SecurityRowCopy.noIdentity, button: .setUpEncryption, links: [], isLoading: false)
        case .thisDeviceUnverified(let options):
            let anotherDevice = !options.verifiers.isEmpty
            let recovery = options.recovery == .configured
            let button: ThisMacAction? = anotherDevice ? .verifyWithAnotherDevice : recovery ? .enterRecoveryKey : nil
            let links: [ThisMacAction] = (anotherDevice && recovery ? [.enterRecoveryKey] : []) + [.resetIdentity]
            self.init(SecurityRowCopy.thisMacUnverified, button: button, links: links, isLoading: false)
        case .verified:
            self.init(SecurityRowCopy.thisMacVerified, button: nil, links: [.resetIdentity], isLoading: false)
        case .identityChanged:
            self.init(SecurityRowCopy.ownIdentityChanged, button: .acceptNewIdentity, links: [.resetIdentity], isLoading: false)
        }
    }

    /// Whether the row's button or one of its links is `action`.
    package func offers(_ action: ThisMacAction) -> Bool {
        button == action || links.contains(action)
    }

    /// A row from its parts.
    private init(_ sentence: String, button: ThisMacAction?, links: [ThisMacAction], isLoading: Bool) {
        self.sentence = sentence
        self.button = button
        self.links = links
        self.isLoading = isLoading
    }
}

/// What the This Mac row's button or a link does.
nonisolated package enum ThisMacAction: Sendable, Equatable {
    /// Verify This Mac…: asks the account's other verified devices to verify this one (`startVerification(.ownDevices)`).
    case verifyWithAnotherDevice
    /// Enter Recovery Key…: the recovery key or passphrase adopts the identity, which verifies this Mac.
    case enterRecoveryKey
    /// Set Up Encryption…, which creates the account's cross-signing identity.
    case setUpEncryption
    /// Accept New Identity: pins the account's changed identity (`acknowledgeIdentityChange`).
    case acceptNewIdentity
    /// Reset Identity…, through the destructive consent [S30].
    case resetIdentity

    /// The control's title.
    package var title: String {
        switch self {
        case .verifyWithAnotherDevice: "Verify This Mac…"
        case .enterRecoveryKey: "Enter Recovery Key…"
        case .setUpEncryption: "Set Up Encryption…"
        case .acceptNewIdentity: "Accept New Identity"
        case .resetIdentity: "Reset Identity…"
        }
    }
}

/// The key storage line of the Recovery row (DESIGN.md 3.14.12): the configuration verdict's one sentence (EI 1.26,
/// never the default-key pointer alone), the verdict's one fix as the row's button, and one quiet link: Reset Key Backup…
/// only for the two backup verdicts, and Enter Recovery Key… beside Change Recovery Key… when recovery is set up. A
/// verdict whose repair no action performs (`publicKeysNotPublished`, whose journal resumes by itself) offers no button.
/// The switch is exhaustive over the verdict, so a new verdict cannot reach the pane without its line.
///
/// The card shows the line beside the This Mac row (`init(_:beside:verifiers:)`), which fits the verdict's line to this
/// Mac's standing; `init(_:)` is the verdict's line on its own.
///
/// ```swift
/// let line = KeyStorageLine(overview.keyStorage, beside: overview.identity, verifiers: overview.verifiers)
/// Text(line.sentence)
/// ```
nonisolated package struct KeyStorageLine: Sendable, Equatable {
    /// The status sentence, ending with a period.
    package let sentence: String
    /// The verdict's fix, when it has one.
    package let fix: KeyStorageFix?
    /// The quiet link after the fix, when the verdict has one.
    package let link: KeyStorageLink?
    /// Whether the row waits for the verdict (at most one frame, 3.14.12).
    package let isLoading: Bool

    /// The line for `verdict`.
    package init(_ verdict: CryptoConfigurationVerdict) {
        switch verdict {
        case .loading:
            self.init(SecurityRowCopy.recoveryLoading, fix: nil, isLoading: true)
        case .consistent, .backupDisabledByPreference:
            self.init(SecurityRowCopy.recoverySetUp, fix: .changeRecoveryKey, link: .enterRecoveryKey)
        case .noSecretStorage:
            self.init(SecurityRowCopy.recoveryMissing, fix: .setUpRecovery)
        case .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage:
            self.init(SecurityRowCopy.recoveryIncomplete, fix: .finishSettingUp)
        case .secretEncryptedWithNonDefaultKey(.megolmBackupV1, _):
            self.init(SecurityRowCopy.recoveryOlderKey, fix: .updateRecovery, link: .resetKeyBackup)
        case .secretEncryptedWithNonDefaultKey:
            self.init(SecurityRowCopy.recoveryOlderKey, fix: .updateRecovery)
        case .secretAlsoEncryptedUnderOtherKeys:
            self.init(SecurityRowCopy.recoveryOtherCopies, fix: .removeOtherCopies)
        case .backupKeyMismatchesBackupVersion, .backupUntrusted:
            self.init(SecurityRowCopy.backupNotTrusted, fix: .enterRecoveryKey, link: .resetKeyBackup)
        case .backupKeyNotHeld:
            self.init(SecurityRowCopy.backupKeyNotHeld, fix: .enterRecoveryKey, link: .resetKeyBackup)
        case .publicKeysNotPublished:
            self.init(SecurityRowCopy.setupUnfinished, fix: nil)
        case .privateKeysMismatchPublished:
            self.init(SecurityRowCopy.identityResetElsewhere, fix: .verifyThisMac)
        }
    }

    /// The line for `verdict` beside the This Mac row of `identity`, while `verifiers` (the account's other devices that
    /// can verify this Mac) can verify it:
    ///
    /// - On a Mac that is not verified yet (unverified, or its own identity changed), the two backup verdicts are this
    ///   Mac's standing, not the backup's: nothing on this Mac trusts the account's identity, so no backup signed by it
    ///   can be trusted here. The line says the backup waits for this Mac, with no button and no Reset Key Backup…, so
    ///   the user cannot delete a backup that is fine from a Mac that cannot judge it. Verifying this Mac (the This Mac
    ///   row's job) settles it, and a backup still untrusted after that shows the verdict's own line. While this Mac's
    ///   standing is read they wait with it. Reset Key Backup… beside a backup key stored only under an older recovery
    ///   key shows beside a verified Mac only, for the same reason.
    /// - Verify This Mac… shows only when a device can verify this Mac (as on the This Mac row, 3.14.11); with none the
    ///   identity-reset line has no button, and the This Mac row keeps the recovery key and Reset Identity….
    /// - The row never repeats a way out the This Mac row offers: Enter Recovery Key… and Verify This Mac… show once,
    ///   on the This Mac row.
    /// - A fix that writes secret storage with this Mac's cross-signing keys (Set Up Recovery…, Change Recovery Key…,
    ///   Finish Setting Up…) shows only beside a verified Mac: every such write needs the account's three private
    ///   cross-signing keys on this Mac, equal to the published ones (EI 1.26), and a Mac that is not verified, whose
    ///   identity changed or that has no identity yet never holds them, so the button could only fail with "This device
    ///   does not hold the keys this needs". Without a recovery the line says recovery waits for this Mac; with one it keeps
    ///   its sentence and offers nothing until this Mac is verified. While this Mac's standing is read they wait with it.
    package init(_ verdict: CryptoConfigurationVerdict, beside identity: OwnIdentityState, verifiers: [DeviceId]) {
        let thisMac = ThisMacRowContent(identity)
        let line: KeyStorageLine =
            switch (verdict, identity) {
            case (.backupUntrusted, .thisDeviceUnverified), (.backupUntrusted, .identityChanged), (.backupKeyMismatchesBackupVersion, .thisDeviceUnverified),
                (.backupKeyMismatchesBackupVersion, .identityChanged), (.backupKeyNotHeld, .thisDeviceUnverified), (.backupKeyNotHeld, .identityChanged):
                KeyStorageLine(SecurityRowCopy.backupAwaitsThisMac, fix: nil)
            case (.backupUntrusted, .loading), (.backupKeyMismatchesBackupVersion, .loading), (.backupKeyNotHeld, .loading):
                KeyStorageLine(.loading)
            case (.privateKeysMismatchPublished, _) where verifiers.isEmpty:
                KeyStorageLine(SecurityRowCopy.identityResetElsewhere, fix: nil)
            case (_, .verified):
                KeyStorageLine(verdict)
            case (_, .loading) where KeyStorageLine(verdict).fix?.needsHeldIdentity == true:
                KeyStorageLine(.loading)
            case (.noSecretStorage, _):
                KeyStorageLine(SecurityRowCopy.recoveryAwaitsThisMac, fix: nil)
            case (.secretEncryptedWithNonDefaultKey(.megolmBackupV1, _), _):
                KeyStorageLine(SecurityRowCopy.recoveryOlderKey, fix: .updateRecovery)
            default:
                KeyStorageLine(verdict).withoutFixNeedingHeldIdentity
            }
        self.init(
            line.sentence, fix: line.fix.flatMap { fix in fix.onThisMacRow.map(thisMac.offers) == true ? nil : fix },
            link: line.link.flatMap { link in link.onThisMacRow.map(thisMac.offers) == true ? nil : link }, isLoading: line.isLoading)
    }

    /// A line from its parts.
    private init(_ sentence: String, fix: KeyStorageFix?, link: KeyStorageLink? = nil, isLoading: Bool = false) {
        self.sentence = sentence
        self.fix = fix
        self.link = link
        self.isLoading = isLoading
    }

    /// The line without a fix that only a Mac holding the account's cross-signing keys can carry out.
    private var withoutFixNeedingHeldIdentity: KeyStorageLine {
        fix?.needsHeldIdentity == true ? KeyStorageLine(sentence, fix: nil, link: link, isLoading: isLoading) : self
    }
}

/// The one fix a key storage verdict offers (3.14.12), each a security action the user completes in a sheet or a
/// confirmation; the pane runs the verdict's own repair (`SecurityRepairOffer`) for the repairs.
nonisolated package enum KeyStorageFix: Sendable, Equatable {
    /// Set Up Recovery….
    case setUpRecovery
    /// Change Recovery Key…, when recovery is set up.
    case changeRecoveryKey
    /// Finish Setting Up…: asks for the recovery key or passphrase and writes the held secrets.
    case finishSettingUp
    /// Update Recovery…: asks for the current key (and the older one when this Mac lacks the secret).
    case updateRecovery
    /// Remove Other Copies…, through the destructive consent [S30].
    case removeOtherCopies
    /// Enter Recovery Key….
    case enterRecoveryKey
    /// Verify This Mac….
    case verifyThisMac

    /// The button's title.
    package var title: String {
        switch self {
        case .setUpRecovery: "Set Up Recovery…"
        case .changeRecoveryKey: "Change Recovery Key…"
        case .finishSettingUp: "Finish Setting Up…"
        case .updateRecovery: "Update Recovery…"
        case .removeOtherCopies: "Remove Other Copies…"
        case .enterRecoveryKey: "Enter Recovery Key…"
        case .verifyThisMac: "Verify This Mac…"
        }
    }

    /// The This Mac row's control that does the same, if one does: the Recovery row leaves it to that row.
    var onThisMacRow: ThisMacAction? {
        switch self {
        case .enterRecoveryKey: .enterRecoveryKey
        case .verifyThisMac: .verifyWithAnotherDevice
        case .setUpRecovery, .changeRecoveryKey, .finishSettingUp, .updateRecovery, .removeOtherCopies: nil
        }
    }

    /// Whether the fix writes secret storage from this Mac's own cross-signing keys, which only a verified Mac holds
    /// (`OperationPreparation.secretStorage` ends any other with `crossSigningKeysNotHeld`). Update Recovery… unlocks the
    /// older key first and adopts the identity it holds, and Remove Other Copies… writes no secret, so neither needs them.
    var needsHeldIdentity: Bool {
        switch self {
        case .setUpRecovery, .changeRecoveryKey, .finishSettingUp: true
        case .updateRecovery, .removeOtherCopies, .enterRecoveryKey, .verifyThisMac: false
        }
    }
}

/// The Recovery row's quiet link (3.14.12).
nonisolated package enum KeyStorageLink: Sendable, Equatable {
    /// Reset Key Backup…, only for `backupKeyMismatchesBackupVersion`, `backupKeyNotHeld`, `backupUntrusted` and the backup
    /// key stored only under an older recovery key (`secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, _)`, whose
    /// older key the user may have lost, EI 1.28 step 12 c), through the destructive consent [S30].
    case resetKeyBackup
    /// Enter Recovery Key…, when recovery is set up.
    case enterRecoveryKey

    /// The link's title.
    package var title: String {
        switch self {
        case .resetKeyBackup: "Reset Key Backup…"
        case .enterRecoveryKey: "Enter Recovery Key…"
        }
    }

    /// The This Mac row's control that does the same, if one does: the Recovery row leaves it to that row.
    var onThisMacRow: ThisMacAction? {
        switch self {
        case .enterRecoveryKey: .enterRecoveryKey
        case .resetKeyBackup: nil
        }
    }
}

/// The user's stored `m.key_backup` choice as the Key backup row reads it (v1.19, EI 1.27).
nonisolated package enum KeyBackupChoice: Sendable, Equatable {
    /// No choice is stored: the row follows what Fabric does.
    case unset
    /// `enabled: true`.
    case enabled
    /// `enabled: false`, written from `writer`.
    case disabled(KeyBackupWriter)

    /// The choice of a stored preference, whose `disabled` was written by `writer`.
    package init(_ preference: BackupPreference, disabledBy writer: KeyBackupWriter) {
        switch preference {
        case .unset: self = .unset
        case .enabled: self = .enabled
        case .disabled: self = .disabled(writer)
        }
    }
}

/// Which device wrote `enabled: false`, as the synced `m.key_backup` tells (`KeyBackupWriterMark`): only a choice made
/// on another device gets its own help line.
nonisolated package enum KeyBackupWriter: Sendable, Equatable {
    /// This Mac: the synced copy carries this device's mark, or this Mac's own write has not come back yet.
    case thisMac
    /// Another of the account's devices: the synced copy reads `enabled: false` without this device's mark.
    case anotherDevice
}

/// What Fabric's key backup is doing now, which the help line reports whatever the stored choice says.
nonisolated package enum KeyBackupActivity: Sendable, Equatable {
    /// Backing up to a trusted current version with `remaining` keys still to upload.
    case backingUp(remaining: Int)
    /// Backing up to a trusted current version, nothing waiting.
    case upToDate
    /// No version, an untrusted one, or backup not running.
    case notBackingUp

    /// The activity of an account's backup state: running only to a known version this Mac trusts with the choice not
    /// `disabled`, with `pendingUploads` keys still to send.
    package init(_ state: BackupState, pendingUploads: Int) {
        guard state.known != nil, state.trust.allowsUpload, state.preference != .disabled else {
            self = .notBackingUp
            return
        }
        self = pendingUploads > 0 ? .backingUp(remaining: pendingUploads) : .upToDate
    }
}

/// The Key backup row (3.14.12): the "Back up message keys" checkbox and its help line. The box shows the user's stored
/// choice; an unset choice follows what Fabric actually does, so the box never claims a backup that is not happening;
/// the help line always comes from what Fabric does, except after another device turned backup off.
///
/// ```swift
/// let row = KeyBackupRowContent(choice: .unset, activity: .upToDate)
/// Toggle(KeyBackupRowContent.title, isOn: .constant(row.isChecked))
/// ```
nonisolated package struct KeyBackupRowContent: Sendable, Equatable {
    /// Whether the box is checked.
    package let isChecked: Bool
    /// The help line under the box.
    package let help: String

    /// The row for the stored `choice` while Fabric's backup does `activity`.
    package init(choice: KeyBackupChoice, activity: KeyBackupActivity) {
        switch choice {
        case .enabled:
            isChecked = true
            help = Self.help(activity)
        case .disabled(.thisMac):
            isChecked = false
            help = Self.help(activity)
        case .disabled(.anotherDevice):
            isChecked = false
            help = SecurityRowCopy.backupOffElsewhere
        case .unset:
            switch activity {
            case .backingUp, .upToDate: isChecked = true
            case .notBackingUp: isChecked = false
            }
            help = Self.help(activity)
        }
    }

    /// The checkbox's title.
    package static let title = "Back up message keys"

    /// The help line of `activity`.
    private static func help(_ activity: KeyBackupActivity) -> String {
        switch activity {
        case .upToDate: SecurityRowCopy.backedUp
        case .backingUp(let remaining): remaining == 1 ? "Backing up… 1 key left." : "Backing up… \(remaining) keys left."
        case .notBackingUp: SecurityRowCopy.notBackedUp
        }
    }
}

/// The words of the encryption card's rows (3.14.12, 3.24.6). Every status line is a sentence ending with a period.
nonisolated package enum SecurityRowCopy {
    /// The This Mac row's title.
    package static let thisMacTitle = "This Mac"
    /// The Recovery row's title.
    package static let recoveryTitle = "Recovery"
    /// The Key backup row's title.
    package static let keyBackupTitle = "Key backup"
    /// The Message keys row's title.
    package static let messageKeysTitle = "Message keys"
    /// The encryption section's title.
    package static let sectionTitle = "Encryption"
    /// While the identity is read.
    package static let thisMacLoading = "Checking this Mac…"
    /// No cross-signing identity.
    package static let noIdentity = "Encryption isn't set up for this account."
    /// This Mac is not verified.
    package static let thisMacUnverified = "This Mac isn't verified."
    /// This Mac is verified.
    package static let thisMacVerified = "This Mac is verified."
    /// The account's own identity changed elsewhere.
    package static let ownIdentityChanged = "Your identity changed on another device."
    /// While the verdict is read.
    package static let recoveryLoading = "Checking recovery…"
    /// `consistent`, `backupDisabledByPreference`.
    package static let recoverySetUp = "Recovery is set up."
    /// `noSecretStorage`.
    package static let recoveryMissing = "Recovery isn't set up."
    /// `noSecretStorage` on a Mac that is not verified yet.
    package static let recoveryAwaitsThisMac = "Recovery can be set up once this Mac is verified."
    /// A secret is missing from secret storage.
    package static let recoveryIncomplete = "Your recovery key doesn't hold all your keys yet."
    /// `secretEncryptedWithNonDefaultKey`.
    package static let recoveryOlderKey = "Some keys are stored under an older recovery key."
    /// `secretAlsoEncryptedUnderOtherKeys`.
    package static let recoveryOtherCopies = "Copies of your keys are also stored under another key."
    /// `backupKeyMismatchesBackupVersion`, `backupUntrusted`.
    package static let backupNotTrusted = "Key backup can't be trusted on this Mac."
    /// `backupKeyNotHeld`.
    package static let backupKeyNotHeld = "This Mac doesn't have your key backup's key yet."
    /// `backupKeyMismatchesBackupVersion`, `backupUntrusted` on a Mac that is not verified yet.
    package static let backupAwaitsThisMac = "Key backup will work once this Mac is verified."
    /// `publicKeysNotPublished`.
    package static let setupUnfinished = "Setting up encryption didn't finish."
    /// `privateKeysMismatchPublished`.
    package static let identityResetElsewhere = "Your identity was reset on another device."
    /// Backup up to date.
    package static let backedUp = "Message keys are backed up to your server."
    /// Backup not running.
    package static let notBackedUp = "Message keys aren't backed up."
    /// Another device turned backup off.
    package static let backupOffElsewhere = "Key backup was turned off on another device."
    /// Export Keys….
    package static let exportKeys = "Export Keys…"
    /// Import Keys….
    package static let importKeys = "Import Keys…"
    /// The turn-off alert's title [S30].
    package static let turnOffTitle = "Turn Off Key Backup?"
    /// The turn-off alert's message.
    package static let turnOffMessage =
        "Keys for new messages won't be saved to your server. Keys already backed up stay there, and you can turn backup on again at any time. Your other devices may also stop backing up."
    /// The turn-off alert's action.
    package static let turnOff = "Turn Off"
    /// The alert's cancel.
    package static let cancel = "Cancel"
}
