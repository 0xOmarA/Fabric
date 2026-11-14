package import FabricE2EE
internal import FabricProtocol
internal import FabricStrings

/// What a message this Mac cannot decrypt says, by the reason EI gives (EI 1.20; `end_to_end_encryption.md`
/// `m.room_key.withheld` codes): why it cannot be read in plain words, and the one place the user can do something about
/// it when there is one. Key requests to the account's other devices and restores from a trusted backup run by
/// themselves (EI 1.22), so a row never asks the user to request a key; it names the remedy that can bring the key, at
/// once, by what the account has (`UndecryptableRemedies`): verifying this Mac only while it is not verified, the recovery
/// key only where the account has key storage for it to unlock, and nothing where neither would help.
///
/// ```swift
/// UndecryptableText.sentence(of: .sentBeforeThisDevice, remedies: facts)   // "Sent before you signed in on this Mac. …"
/// UndecryptableText.remedy(of: .sentBeforeThisDevice, remedies: facts)     // .openEncryptionSettings, or nil
/// ```
nonisolated package enum UndecryptableText {
    /// The row's sentence for `reason`, naming the remedies `remedies` offers.
    package static func sentence(of reason: UndecryptableReason, remedies: UndecryptableRemedies = .unknown) -> String {
        switch reason {
        case .keyNotYetReceived: L10n.timelineUndecryptableKeyNotReceived()
        case .sentBeforeThisDevice:
            switch (remedies.thisMac, remedies.keyStorage) {
            case (.unverified, true): L10n.timelineUndecryptableBeforeThisDevice()
            case (.unverified, false): L10n.timelineUndecryptableBeforeThisDeviceVerify()
            case (.verified, true), (.unknown, true): L10n.timelineUndecryptableBeforeThisDeviceRecovery()
            case (.verified, false), (.unknown, false): L10n.timelineUndecryptableBeforeThisDeviceOnly()
            }
        case .sentBeforeJoin: L10n.timelineUndecryptableBeforeJoin()
        case .withheld(let code): withheld(code)
        case .awaitingBackup: L10n.timelineUndecryptableRestoring()
        case .askingOtherDevices: remedies.keyStorage ? L10n.timelineUndecryptableAskingOrRecovery() : L10n.timelineUndecryptableAsking()
        case .backupCopyUnusable: L10n.timelineUndecryptableBackupUnusable()
        case .ratchetedPastIndex: remedies.keyStorage ? L10n.timelineUndecryptableLaterKeyOnly() : L10n.timelineUndecryptableLaterKeyOnlyBare()
        case .olmChannelBroken: L10n.timelineUndecryptableRepairing()
        case .duplicateIndex: L10n.timelineUndecryptableReplayed()
        case .invalid: L10n.timelineUndecryptableDamaged()
        case .unsupportedAlgorithm: L10n.timelineUndecryptableUnsupported()
        case .unknown: L10n.timelineUndecryptable()
        }
    }

    /// What the user can do about `reason` from the row with what the account has (`remedies`), or nil where nothing
    /// they do would bring the key (it is on its way, the sender decided, the message itself is at fault, or neither
    /// verifying this Mac nor a recovery key is there to help): the link of the remedy the sentence names.
    package static func remedy(of reason: UndecryptableReason, remedies: UndecryptableRemedies) -> TimelineRowAction? {
        switch reason {
        case .sentBeforeThisDevice:
            remedies.thisMac == .unverified || remedies.keyStorage ? .openEncryptionSettings : nil
        case .ratchetedPastIndex, .askingOtherDevices:
            remedies.keyStorage ? .openEncryptionSettings : nil
        case .withheld(.unverified):
            remedies.thisMac == .verified ? nil : .openEncryptionSettings
        case .backupCopyUnusable:
            .openEncryptionSettings
        case .keyNotYetReceived, .sentBeforeJoin, .withheld, .awaitingBackup, .olmChannelBroken, .duplicateIndex, .invalid, .unsupportedAlgorithm, .unknown:
            nil
        }
    }

    /// The most `reason` can offer from the row, whatever the account has: the link the row's actions start from, which
    /// `remedy(of:remedies:)` narrows to what the account's remedies allow.
    package static func remedy(of reason: UndecryptableReason) -> TimelineRowAction? {
        remedy(of: reason, remedies: UndecryptableRemedies(thisMac: .unverified, keyStorage: true))
    }

    /// The sentence of a key the sender's device withheld with `code`.
    private static func withheld(_ code: WithheldCode) -> String {
        switch code {
        case .unverified: L10n.timelineUndecryptableWithheldUnverified()
        case .blacklisted: L10n.timelineUndecryptableWithheldBlocked()
        case .unauthorised: L10n.timelineUndecryptableWithheldUnauthorised()
        case .unavailable: L10n.timelineUndecryptableWithheldUnavailable()
        case .noOlm: L10n.timelineUndecryptableWithheldNoSecureConnection()
        case .historyNotShared: L10n.timelineUndecryptableHistoryNotShared()
        case .unknown: L10n.timelineUndecryptableWithheld()
        }
    }
}

/// What the account has that could bring the key of a message this Mac cannot decrypt, which its row names: whether this
/// Mac can still be verified by another device, and whether the account has key storage the recovery key unlocks.
nonisolated package struct UndecryptableRemedies: Sendable, Hashable {
    /// Where this Mac stands.
    package enum ThisMac: Sendable, Hashable {
        /// Cross-signed: verifying it again brings nothing.
        case verified
        /// Not verified yet, and the account has an identity its other devices can verify it with.
        case unverified
        /// Not known yet (the account's security not read), or no identity to verify against.
        case unknown
    }

    /// Where this Mac stands.
    package let thisMac: ThisMac
    /// Whether the account has key storage (recovery) the recovery key unlocks.
    package let keyStorage: Bool

    /// Remedies from their parts.
    package init(thisMac: ThisMac, keyStorage: Bool) {
        self.thisMac = thisMac
        self.keyStorage = keyStorage
    }

    /// Nothing known: a row names no remedy it cannot vouch for.
    package static let unknown = UndecryptableRemedies(thisMac: .unknown, keyStorage: false)
}
