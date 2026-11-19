package import FabricE2EE
package import FabricPresentation
internal import FabricProtocol
internal import FabricStrings

/// What a message this Mac cannot decrypt shows (EI 1.20; DESIGN 3.8.3): while a key may still come (a request to the
/// account's other devices awaits its answer, the key backup is being read, the channel to the sender's device is being
/// repaired: what is under way for it has not run out), DESIGN's waiting row, "Waiting for this message…", and nothing else; otherwise "Unable to decrypt · " and a
/// short reason, then Why?, which opens a popover with the full sentence and the one fix where there is one. A message
/// from before this Mac signed in says only its short reason: the one line per conversation under the newest of them
/// (`TimelineRowContext.historyKeys`) carries the fix. Key requests and restores from a trusted backup run by themselves
/// (EI 1.22), so nothing asks the person to request a key, and nothing says a request is under way: the owner read
/// "Asking your other devices for this message's key…" on every screenful of history as something wrong (2026-11-17).
///
/// ```swift
/// UndecryptableText.showing(.askingOtherDevices(.sentBeforeThisDevice))   // .waiting
/// UndecryptableText.line(of: .keyNotYetReceived)                          // "Unable to decrypt · Key not received"
/// UndecryptableText.fix(of: .sentBeforeThisDevice, remedies: facts)       // .restoreFromRecoveryKey, or nil
/// ```
nonisolated package enum UndecryptableText {
    /// How a row shows `reason`.
    package static func showing(_ reason: UndecryptableReason) -> UnreadableShowing {
        switch reason {
        // Only while something under way can still bring the key: the session's first request and its answer window (EI
        // reads the asking over the stored reason only then), a backup restore or fetch outstanding, a channel repair.
        // Once those ran out the row says why; the later asks go on silently and a key that comes still decrypts it.
        case .askingOtherDevices, .awaitingBackup, .olmChannelBroken: .waiting
        case .keyNotYetReceived: .unable(short: L10n.timelineUnreadableKeyNotReceived(), explained: true)
        case .sentBeforeThisDevice: .unable(short: L10n.timelineUnreadableBeforeThisMac(), explained: false)
        case .sentBeforeJoin, .withheld(.historyNotShared): .unable(short: L10n.timelineUnreadableBeforeJoin(), explained: true)
        case .withheld(.unverified): .unable(short: L10n.timelineUnreadableThisMacUnverified(), explained: true)
        case .withheld: .unable(short: L10n.timelineUnreadableNotShared(), explained: true)
        case .backupCopyUnusable: .unable(short: L10n.timelineUnreadableBackupUnusable(), explained: true)
        case .ratchetedPastIndex: .unable(short: L10n.timelineUnreadableLaterOnly(), explained: true)
        case .invalid(.senderMismatch): .unable(short: L10n.timelineUnreadableSenderMismatch(), explained: true)
        case .invalid(.senderIdentityChanged): .unable(short: L10n.timelineUnreadableSenderIdentityChanged(), explained: true)
        case .duplicateIndex, .invalid: .unable(short: L10n.timelineUnreadableDamaged(), explained: true)
        case .unsupportedAlgorithm: .unable(short: L10n.timelineUnreadableUnsupported(), explained: true)
        case .unknown: .unable(short: nil, explained: false)
        }
    }

    /// The row's one line for `reason`: "Waiting for this message" (the row adds the ellipsis, as the waiting row does),
    /// or "Unable to decrypt · " and the short reason.
    package static func line(of reason: UndecryptableReason) -> String {
        switch showing(reason) {
        case .waiting: L10n.timelineAwaitingDecryption()
        case .unable(let short?, _): short
        case .unable(nil, _): L10n.timelineUnableToDecrypt()
        }
    }

    /// The full sentence for `reason`, which Why? shows, naming the remedies `remedies` offers; a reason whose key may
    /// still come has the waiting row's words.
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
        case .askingOtherDevices, .awaitingBackup, .olmChannelBroken: L10n.timelineAwaitingDecryption()
        case .backupCopyUnusable: L10n.timelineUndecryptableBackupUnusable()
        case .ratchetedPastIndex: remedies.keyStorage ? L10n.timelineUndecryptableLaterKeyOnly() : L10n.timelineUndecryptableLaterKeyOnlyBare()
        case .duplicateIndex: L10n.timelineUndecryptableReplayed()
        case .invalid(.senderMismatch): L10n.timelineUndecryptableSenderMismatch()
        case .invalid(.senderIdentityChanged): L10n.timelineUndecryptableSenderIdentityChanged()
        case .invalid: L10n.timelineUndecryptableDamaged()
        case .unsupportedAlgorithm: L10n.timelineUndecryptableUnsupported()
        case .unknown: L10n.timelineUndecryptable()
        }
    }

    /// The one fix for `reason` with what the account has (`remedies`), or nil where nothing the person does would bring
    /// the key (it may still come, the sender decided, the message itself is at fault, or neither verifying this Mac nor a
    /// recovery key is there to help). The recovery key comes first: with key storage it restores from the backup and
    /// verifies this Mac in one step.
    package static func fix(of reason: UndecryptableReason, remedies: UndecryptableRemedies) -> UnreadableFix? {
        fixes(of: reason, remedies: remedies).first
    }

    /// Every fix for `reason` with what the account has, the one to offer first first. An account without key storage
    /// has no backup to restore from, so it is never offered the recovery key: its keys can come only from another device
    /// of the account or from a key file exported there (Import Keys…), and Set Up Recovery… keeps the next Mac out of
    /// the same place where this Mac can set it up (it is verified) (the lead's decision of 2026-11-17).
    package static func fixes(of reason: UndecryptableReason, remedies: UndecryptableRemedies) -> [UnreadableFix] {
        let fromElsewhere: [UnreadableFix] =
            remedies.noKeyStorage ? [.importKeys] + (remedies.thisMac == .verified ? [.setUpRecovery] : []) : []
        switch reason {
        case .sentBeforeThisDevice, .keyNotYetReceived:
            if remedies.keyStorage {
                return [.restoreFromRecoveryKey]
            }
            return (remedies.thisMac == .unverified ? [.verifyThisMac] : []) + fromElsewhere
        case .ratchetedPastIndex:
            return remedies.keyStorage ? [.restoreFromRecoveryKey] : fromElsewhere
        default:
            return singleFix(of: reason, remedies: remedies).map { [$0] } ?? []
        }
    }

    /// The one fix of the reasons whose key no file or backup would bring.
    private static func singleFix(of reason: UndecryptableReason, remedies: UndecryptableRemedies) -> UnreadableFix? {
        switch reason {
        case .sentBeforeThisDevice, .keyNotYetReceived, .ratchetedPastIndex:
            nil
        case .withheld(.unverified):
            remedies.thisMac == .verified ? nil : .verifyThisMac
        case .backupCopyUnusable:
            .restoreFromRecoveryKey
        case .sentBeforeJoin, .withheld, .awaitingBackup, .askingOtherDevices, .olmChannelBroken, .duplicateIndex, .invalid, .unsupportedAlgorithm,
            .unknown:
            nil
        }
    }

    /// The link the row draws after its line: Why? where the popover says more than the line, else none. A message from
    /// before this Mac draws none: the line under the newest of them names the fix once for the conversation.
    package static func link(of reason: UndecryptableReason) -> TimelineRowAction? {
        guard case .unable(_, explained: true) = showing(reason) else {
            return nil
        }
        return .explainUnreadable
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

/// How an unreadable message's row shows (DESIGN 3.8.3).
nonisolated package enum UnreadableShowing: Sendable, Hashable {
    /// Its key may still come: "Waiting for this message…".
    case waiting
    /// It cannot be read now: its line, "Unable to decrypt · " and the short reason (nil for the bare "Unable to
    /// decrypt"), and whether Why? says more.
    case unable(short: String?, explained: Bool)
}

/// A thing the person can do that may bring an unreadable message's key, each its own control wherever it stands (the
/// lead's decision of 2026-11-18): Restore from Recovery Key…, Import Keys… and Set Up Recovery… open their sheet over the
/// window they were pressed in (`TimelineRowAction` of the same names); Verify This Mac… runs the verification as the
/// foot's Verify… does.
nonisolated package enum UnreadableFix: Sendable, Hashable {
    /// The account has key storage: the recovery key restores keys from the key backup.
    case restoreFromRecoveryKey
    /// This Mac is not verified and another device of the account can verify it.
    case verifyThisMac
    /// The account has no key storage: a key file exported on another device brings the keys (Import Keys…).
    case importKeys
    /// The account has no key storage and this verified Mac can set it up, so the next Mac is not in the same place.
    case setUpRecovery

    /// The row action that carries the fix out: the same control as at the window's foot, which opens its sheet over
    /// the window it was pressed in.
    package var action: TimelineRowAction {
        switch self {
        case .restoreFromRecoveryKey: .restoreFromRecoveryKey
        case .verifyThisMac: .verifyThisMac
        case .importKeys: .importKeys
        case .setUpRecovery: .setUpRecovery
        }
    }

    /// The fix's button title.
    package var title: String {
        switch self {
        case .restoreFromRecoveryKey: L10n.timelineRestoreFromRecoveryKey()
        case .verifyThisMac: L10n.timelineVerifyThisMac()
        case .importKeys: L10n.timelineImportKeys()
        case .setUpRecovery: L10n.timelineSetUpRecovery()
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
    /// Whether entering the recovery key brings the key backup's keys here: recovery is set up and holds the key of a
    /// trusted backup this Mac does not hold (`backupKeyNotHeld`); never where the restore would bring nothing.
    package let keyStorage: Bool
    /// Whether the account has no key storage at all (recovery read as not set up): no backup holds any key, so the
    /// recovery key is never offered, and Import Keys… is.
    package let noKeyStorage: Bool

    /// Remedies from their parts.
    package init(thisMac: ThisMac, keyStorage: Bool, noKeyStorage: Bool = false) {
        self.noKeyStorage = noKeyStorage
        self.thisMac = thisMac
        self.keyStorage = keyStorage
    }

    /// Nothing known: a row names no remedy it cannot vouch for.
    package static let unknown = UndecryptableRemedies(thisMac: .unknown, keyStorage: false)
}

/// The line a conversation shows once under the newest unreadable message from before this Mac signed in (DESIGN 3.8.3;
/// the lead's decision of 2026-11-17 on the owner's report): what may bring those messages' keys, with its one fix. It
/// sits under the newest of them, not above the oldest, so loading older history never moves it; each of those messages
/// says only "Unable to decrypt · Sent before this Mac", or waits while its key is asked for.
///
/// ```swift
/// let line = HistoryKeysLine.of(rows, remedies: remedies)   // nil without such a message or without a fix
/// ```
nonisolated package struct HistoryKeysLine: Sendable, Hashable {
    /// The row that draws the line under its own.
    package let row: TimelineRowID
    /// The fix it names.
    package let fix: UnreadableFix

    /// A line from its parts.
    package init(row: TimelineRowID, fix: UnreadableFix) {
        self.row = row
        self.fix = fix
    }

    /// The line among `rows` (in the list's order, oldest first) for an account with `remedies`: under the newest message
    /// from before this Mac whose key is not here (asked for or not), with the fix those messages share; nil without one.
    package static func of(_ rows: [TimelineItem], remedies: UndecryptableRemedies) -> HistoryKeysLine? {
        guard let fix = UndecryptableText.fix(of: .sentBeforeThisDevice, remedies: remedies),
            let newest = rows.last(where: { item in
                guard case .undecryptable(_, let reason) = item.content else {
                    return false
                }
                return reason.withoutAsking == .sentBeforeThisDevice
            })
        else {
            return nil
        }
        return HistoryKeysLine(row: newest.id, fix: fix)
    }

    /// The words of the line.
    package var words: String {
        switch fix {
        case .restoreFromRecoveryKey: L10n.timelineHistoryKeysInBackup()
        case .verifyThisMac: L10n.timelineHistoryKeysVerify()
        case .importKeys, .setUpRecovery: L10n.timelineHistoryKeysNoBackup()
        }
    }
}

/// The reason a row reads under the asking overlay.
extension UndecryptableReason {
    /// The reason under the asking: the stored one while this device asks its other devices for the key.
    nonisolated package var withoutAsking: UndecryptableReason {
        if case .askingOtherDevices(let stored) = self {
            return stored.withoutAsking
        }
        return self
    }
}
