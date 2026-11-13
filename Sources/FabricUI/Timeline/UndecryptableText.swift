package import FabricE2EE
internal import FabricProtocol
internal import FabricStrings

/// What a message this Mac cannot decrypt says, by the reason EI gives (EI 1.20; `end_to_end_encryption.md`
/// `m.room_key.withheld` codes): why it cannot be read in plain words, and the one place the user can do something about
/// it when there is one. Key requests to the account's other devices and restores from a trusted backup run by
/// themselves (EI 1.22), so a row never asks the user to request a key; it points to Settings › Privacy & Security only
/// where verifying this Mac or entering the recovery key is what would bring the key.
///
/// ```swift
/// UndecryptableText.sentence(of: .sentBeforeThisDevice)   // "Sent before you signed in on this Mac. …"
/// UndecryptableText.remedy(of: .sentBeforeThisDevice)     // .openEncryptionSettings
/// ```
nonisolated package enum UndecryptableText {
    /// The row's sentence for `reason`.
    package static func sentence(of reason: UndecryptableReason) -> String {
        switch reason {
        case .keyNotYetReceived: L10n.timelineUndecryptableKeyNotReceived()
        case .sentBeforeThisDevice: L10n.timelineUndecryptableBeforeThisDevice()
        case .sentBeforeJoin: L10n.timelineUndecryptableBeforeJoin()
        case .withheld(let code): withheld(code)
        case .awaitingBackup: L10n.timelineUndecryptableRestoring()
        case .askingOtherDevices: L10n.timelineUndecryptableAsking()
        case .backupCopyUnusable: L10n.timelineUndecryptableBackupUnusable()
        case .ratchetedPastIndex: L10n.timelineUndecryptableLaterKeyOnly()
        case .olmChannelBroken: L10n.timelineUndecryptableRepairing()
        case .duplicateIndex: L10n.timelineUndecryptableReplayed()
        case .invalid: L10n.timelineUndecryptableDamaged()
        case .unsupportedAlgorithm: L10n.timelineUndecryptableUnsupported()
        case .unknown: L10n.timelineUndecryptable()
        }
    }

    /// What the user can do about `reason` from the row, or nil where nothing they do would bring the key (it is on its
    /// way, the sender decided, or the message itself is at fault).
    package static func remedy(of reason: UndecryptableReason) -> TimelineRowAction? {
        switch reason {
        // Another verified device of the account, or the key backup the recovery key opens, may hold the key.
        case .sentBeforeThisDevice, .backupCopyUnusable, .ratchetedPastIndex, .withheld(.unverified):
            .openEncryptionSettings
        case .keyNotYetReceived, .sentBeforeJoin, .withheld, .awaitingBackup, .askingOtherDevices, .olmChannelBroken, .duplicateIndex, .invalid,
            .unsupportedAlgorithm, .unknown:
            nil
        }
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
