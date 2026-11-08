package import FabricE2EE

/// The This Mac row of Settings › Privacy & Security's encryption card (DESIGN.md 3.24.6, 3.14.11, 3.14.15): one status
/// sentence for this Mac's standing in its account's identity, at most one button, and Reset Identity… as a quiet link
/// for a verified Mac. The sheet behind Verify This Mac… holds Reset Identity… for an unverified one, so the row never
/// shows both.
///
/// ```swift
/// let row = ThisMacRowContent(overview.identity)
/// if row.button == .verifyThisMac { showVerifyThisMac() }
/// ```
nonisolated package struct ThisMacRowContent: Sendable, Equatable {
    /// The status sentence, ending with a period.
    package let sentence: String
    /// The row's one button, when its state calls for one.
    package let button: ThisMacAction?
    /// The quiet link after the line, when its state names one.
    package let link: ThisMacAction?
    /// Whether the row's controls wait (the first read has not finished).
    package let isLoading: Bool

    /// The row for `state`.
    package init(_ state: OwnIdentityState) {
        switch state {
        case .loading:
            self.init(SecurityRowCopy.thisMacLoading, button: nil, link: nil, isLoading: true)
        case .noIdentity:
            self.init(SecurityRowCopy.noIdentity, button: .setUpEncryption, link: nil, isLoading: false)
        case .thisDeviceUnverified:
            self.init(SecurityRowCopy.thisMacUnverified, button: .verifyThisMac, link: nil, isLoading: false)
        case .verified:
            self.init(SecurityRowCopy.thisMacVerified, button: nil, link: .resetIdentity, isLoading: false)
        case .identityChanged:
            self.init(SecurityRowCopy.ownIdentityChanged, button: .verifyThisMac, link: nil, isLoading: false)
        }
    }

    /// A row from its parts.
    private init(_ sentence: String, button: ThisMacAction?, link: ThisMacAction?, isLoading: Bool) {
        self.sentence = sentence
        self.button = button
        self.link = link
        self.isLoading = isLoading
    }
}

/// What the This Mac row's button or link does.
nonisolated package enum ThisMacAction: Sendable, Equatable {
    /// Verify This Mac… (3.14.11's sheet: another device, the recovery key, or Reset Identity…).
    case verifyThisMac
    /// Set Up Encryption…, which creates the account's cross-signing identity.
    case setUpEncryption
    /// Reset Identity…, through the destructive consent [S30].
    case resetIdentity

    /// The control's title.
    package var title: String {
        switch self {
        case .verifyThisMac: "Verify This Mac…"
        case .setUpEncryption: "Set Up Encryption…"
        case .resetIdentity: "Reset Identity…"
        }
    }
}

/// The key storage line of the Recovery row (DESIGN.md 3.14.12): the configuration verdict's one sentence (EI 1.26,
/// never the default-key pointer alone), the verdict's one fix as the row's button, and Reset Key Backup… as the quiet
/// link only for the two backup verdicts. The switch is exhaustive over the verdict, so a new verdict cannot reach the
/// pane without its line.
///
/// ```swift
/// let line = KeyStorageLine(overview.keyStorage)
/// Text(line.sentence)
/// ```
nonisolated package struct KeyStorageLine: Sendable, Equatable {
    /// The status sentence, ending with a period.
    package let sentence: String
    /// The verdict's fix, when it has one.
    package let fix: KeyStorageFix?
    /// Whether Reset Key Backup… sits beside the fix: only for `backupKeyMismatchesBackupVersion` and `backupUntrusted`.
    package let offersBackupReset: Bool
    /// Whether the row waits for the verdict (at most one frame, 3.14.12).
    package let isLoading: Bool

    /// The line for `verdict`.
    package init(_ verdict: CryptoConfigurationVerdict) {
        switch verdict {
        case .loading:
            self.init(SecurityRowCopy.recoveryLoading, fix: nil, isLoading: true)
        case .consistent, .backupDisabledByPreference:
            self.init(SecurityRowCopy.recoverySetUp, fix: nil)
        case .noSecretStorage:
            self.init(SecurityRowCopy.recoveryMissing, fix: .setUpRecovery)
        case .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage:
            self.init(SecurityRowCopy.recoveryIncomplete, fix: .finishSettingUp)
        case .secretEncryptedWithNonDefaultKey:
            self.init(SecurityRowCopy.recoveryOlderKey, fix: .updateRecovery)
        case .secretAlsoEncryptedUnderOtherKeys:
            self.init(SecurityRowCopy.recoveryOtherCopies, fix: .removeOtherCopies)
        case .backupKeyMismatchesBackupVersion, .backupUntrusted:
            self.init(SecurityRowCopy.backupNotTrusted, fix: .enterRecoveryKey, offersBackupReset: true)
        case .publicKeysNotPublished:
            self.init(SecurityRowCopy.setupUnfinished, fix: .finishSettingUp)
        case .privateKeysMismatchPublished:
            self.init(SecurityRowCopy.identityResetElsewhere, fix: .verifyThisMac)
        }
    }

    /// A line from its parts.
    private init(_ sentence: String, fix: KeyStorageFix?, offersBackupReset: Bool = false, isLoading: Bool = false) {
        self.sentence = sentence
        self.fix = fix
        self.offersBackupReset = offersBackupReset
        self.isLoading = isLoading
    }

    /// The quiet link's title.
    package static let resetKeyBackup = "Reset Key Backup…"
}

/// The one fix a key storage verdict offers (3.14.12), each a security action the user completes in a sheet.
nonisolated package enum KeyStorageFix: Sendable, Equatable {
    /// Set Up Recovery….
    case setUpRecovery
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
        case .finishSettingUp: "Finish Setting Up…"
        case .updateRecovery: "Update Recovery…"
        case .removeOtherCopies: "Remove Other Copies…"
        case .enterRecoveryKey: "Enter Recovery Key…"
        case .verifyThisMac: "Verify This Mac…"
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

/// Which device wrote `enabled: false`: only a choice made on another device gets its own help line.
nonisolated package enum KeyBackupWriter: Sendable, Equatable {
    /// This Mac, or a writer Fabric cannot tell apart from it.
    case thisMac
    /// Another of the account's devices.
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
    /// A secret is missing from secret storage.
    package static let recoveryIncomplete = "Your recovery key doesn't hold all your keys yet."
    /// `secretEncryptedWithNonDefaultKey`.
    package static let recoveryOlderKey = "Some keys are stored under an older recovery key."
    /// `secretAlsoEncryptedUnderOtherKeys`.
    package static let recoveryOtherCopies = "Copies of your keys are also stored under another key."
    /// `backupKeyMismatchesBackupVersion`, `backupUntrusted`.
    package static let backupNotTrusted = "Key backup can't be trusted on this Mac."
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
