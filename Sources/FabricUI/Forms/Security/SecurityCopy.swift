internal import FabricPresentation
internal import FabricE2EE
internal import FabricCore
internal import Foundation

/// The sentences of the security pane and its confirmations (ES 1.8.11, EI E7): one exhaustive function per kind of
/// fact, so a new terminal state of an identity operation cannot appear without a sentence for it.
///
/// ```swift
/// Text(SecurityCopy.result(result))
/// ```
nonisolated package enum SecurityCopy {
    /// Title of the security pane.
    package static let title = "Security"
    /// The button that sets recovery up.
    package static let setUpRecovery = "Set Up Recovery…"
    /// The button that changes the recovery key.
    package static let changeRecoveryKey = "Change Recovery Key…"
    /// The button that unlocks with the recovery key.
    package static let enterRecovery = "Enter Recovery Key…"
    /// The button that turns on the key backup.
    package static let enableBackup = "Turn On Key Backup"
    /// The button that resets the key backup.
    package static let resetBackup = "Reset Key Backup…"
    /// The button that resets the key backup without the recovery key.
    package static let resetWithoutKey = "Reset Without Recovery Key"
    /// The button that resets the key backup accepting the loss of the keys only the old backup holds.
    package static let resetAnyway = "Reset Anyway…"
    /// Why the reset asks for the recovery key.
    package static let resetBackupKeyHelp =
        "The new backup is protected with your recovery key, so your other devices can open it. Without the key, only this Mac can open it until you enter the key."
    /// The button that resets the identity.
    package static let resetIdentity = "Reset Identity…"
    /// The button that verifies this device.
    package static let verifyThisDevice = "Verify This Device"
    /// The button that exports keys.
    package static let exportKeys = "Export Room Keys…"
    /// The button that imports keys.
    package static let importKeys = "Import Room Keys…"
    /// The button that dismisses a result.
    package static let done = "Done"
    /// The button that confirms a destructive action.
    package static let confirm = "Continue"
    /// The button that declines a destructive action.
    package static let decline = "Cancel"
    /// Progress text while an action runs.
    package static let working = "Working…"
    /// Label of the passphrase field.
    package static let passphraseField = "Passphrase"
    /// The second field of a passphrase being made (recovery, a key export), which must hold the same text.
    package static let repeatPassphraseField = "Repeat passphrase"
    /// Under the second field while it holds other text than the first.
    package static let passphrasesDiffer = "The passphrases don't match."
    /// Label of the recovery key field.
    package static let recoveryKeyField = "Recovery key"
    /// The recovery key field's words while empty (DESIGN 3.14.11).
    package static let recoveryKeyPlaceholder = "Recovery key or passphrase"
    /// Label of the field for the older recovery key a repair may need.
    package static let olderRecoveryKeyField = "Older recovery key or passphrase"
    /// What the older key's field is for.
    package static let olderRecoveryKeyHelp = "Needed only when this Mac doesn't hold the keys stored under the older recovery key."
    /// Label of the choice of a random recovery key.
    package static let randomKeyChoice = "Make a recovery key for me"
    /// Label of the choice of a passphrase.
    package static let passphraseChoice = "Use a passphrase"
    /// Explanation shown with a recovery key that is shown once.
    package static let recoveryKeyOnce = "Keep this recovery key somewhere safe. It is the only way to recover your encrypted messages if you lose all your devices. Type its last group to confirm you saved it; until then this Mac keeps it and reminds you."
    /// The button beside a shown recovery key that copies it, as a secret the pasteboard keeps a minute and a half.
    package static let copyRecoveryKey = "Copy"
    /// The field under a shown recovery key in which the person types its last group to confirm they saved it.
    package static let recoveryKeyLastGroup = "Last group of the key"
    /// The title over a new recovery key shown in the main window's sheet (C-429).
    package static let recoveryKeyShownTitle = "Your recovery key"
    /// Confirms the shown recovery key was saved; on once the field holds its last group.
    package static let recoveryKeySaved = "I Saved It"
    /// Under the last-group field once a whole group was typed that is not the key's last one (C-236).
    package static let recoveryKeyGroupWrong = "That isn't the last group of your key. Check the key you saved."
    /// Leaves the shown recovery key unconfirmed: this Mac keeps it and the reminders go on.
    package static let later = "Later"

    /// What the user loses, named on the confirmation; `recoveryMissing` says the account has no recovery yet, so the
    /// new backup is opened elsewhere only once recovery is set up, never by a recovery key the user does not have.
    package static func consequence(_ consequence: SecurityConsequence, recoveryMissing: Bool = false) -> String {
        if case .newBackupOnlyOnThisMac = consequence, recoveryMissing {
            return "Only this Mac can open the new backup until you set up recovery."
        }
        return switch consequence {
        case .otherDevicesMustVerifyAgain: "Every other device of your account has to be verified again."
        case .recoveryKeyReplaced: "Your current recovery key stops working; you get a new one."
        case .contactsSeeNewIdentity: "People who verified you will see that your identity changed."
        case .oldBackupUnusable: "Keys backed up so far can no longer be restored from the old backup."
        case .newBackupOnlyOnThisMac: "Until you enter your recovery key, only this Mac can open the new backup."
        case .keysOnlyInOldBackupLost(let count):
            "\(count == 1 ? "1 message key is" : "\(count) message keys are") only in the old backup. The messages they unlock can no longer be read."
        case .userBecomesUnverified: "This person is no longer marked as verified."
        case .otherKeysLoseAccess: "Anyone who has one of your other recovery keys can no longer read this secret."
        case .newKeysNotBackedUp:
            "Keys for new messages won't be saved to your server. Keys already backed up stay there, and you can turn backup on again at any time. Your other devices may also stop backing up."
        }
    }

    /// The title of a confirmation.
    package static func confirmationTitle(_ action: SecurityAction) -> String {
        switch action {
        case .resetIdentity: "Reset your identity?"
        case .resetBackup, .resetBackupLosingKeys: "Reset the key backup?"
        case .withdrawVerification: "Withdraw verification?"
        case .removeOtherCopies: "Remove the other copies?"
        case .disableBackup: "Turn off key backup?"
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .bootstrapCrossSigning, .enableBackup, .exportKeys, .importKeys,
            .startVerification, .acknowledgeIdentityChange, .storeHeldSecrets, .reencryptUnderDefault, .showKeptRecoveryKey, .confirmRecoveryKeySaved:
            "Continue?"
        }
    }

    /// How an action ended, in words.
    package static func result(_ result: SecurityResult) -> String {
        switch result {
        case .completed(let completion): completed(completion)
        case .identityOperationEnded(let end): ended(end)
        case .consentRequired(let count):
            "The key backup holds \(count == 1 ? "1 message key" : "\(count) message keys") this Mac couldn't restore. Nothing was changed; reset anyway to lose them."
        case .cancelledByUser: "Cancelled. Nothing was changed."
        case .refused(let refusal): refused(refusal)
        case .failed(let failure): failed(failure)
        case .timedOut: "This is taking longer than expected. Fabric keeps working on it in the background; look again in a moment."
        }
    }

    /// What a successful action says.
    private static func completed(_ completion: SecurityCompletion) -> String {
        switch completion {
        case .done: "Done."
        case .recoveryKeyCreated(.some): "Recovery is set up."
        case .recoveryKeyCreated(.none): "Recovery is set up with your passphrase."
        case .keptRecoveryKey: "Recovery is set up. Save your recovery key, then confirm it."
        case .recoveryKeyConfirmed: "Your recovery key is saved."
        case .recoveryUnlocked: "Your recovery key was accepted."
        case .backupKeyAccepted: "Your backup key was accepted. Fabric is restoring your messages from the key backup."
        case .exported(let count, 0): "Exported \(count) room keys."
        case .exported(let count, let skipped): "Exported \(count) room keys. \(skipped) could not be read and are not in the file."
        case .imported(let counts): importFinished(counts)
        case .verificationStarted: "Verification started. Continue on the other device."
        case .verificationWithdrawn: "Verification withdrawn."
        }
    }

    /// What a finished import says: that it finished, how many keys it imported, held and refused, those already on this
    /// Mac when there were any, and each reason for a refusal that occurred.
    ///
    ///     Import finished: 9,512 keys imported, 100 held until a message needs them, 23 refused. 30 were already on
    ///     this Mac. Refused: 10 name no signing key, 8 could not be read, 3 contradict keys this Mac holds, 2 name an
    ///     invalid signing key.
    static func importFinished(_ counts: KeyImportCounts) -> String {
        let refused = counts.refused
        var text = "Import finished: \(keys(counts.imported)) imported, \(counts.held.formatted()) held until a message needs them, \(refused.total.formatted()) refused."
        if counts.alreadyHere > 0 {
            text += " \(counts.alreadyHere.formatted()) \(counts.alreadyHere == 1 ? "was" : "were") already on this Mac."
        }
        let reasons = [
            (refused.noSigningKey, "name no signing key", "names no signing key"),
            (refused.unreadable, "could not be read", "could not be read"),
            (refused.contradicting, "contradict keys this Mac holds", "contradicts a key this Mac holds"),
            (refused.invalidSigningKey, "name an invalid signing key", "names an invalid signing key"),
            (refused.unsupportedAlgorithm, "use an encryption Fabric does not support", "uses an encryption Fabric does not support"),
        ].filter { $0.0 > 0 }.map { count, many, one in "\(count.formatted()) \(count == 1 ? one : many)" }
        if !reasons.isEmpty {
            text += " Refused: " + reasons.joined(separator: ", ") + "."
        }
        return text
    }

    /// `count` keys, as "1 key" or "9,512 keys".
    private static func keys(_ count: Int) -> String {
        "\(count.formatted()) \(count == 1 ? "key" : "keys")"
    }

    /// What each terminal state of an identity operation says.
    private static func ended(_ end: IdentityOperationEnd) -> String {
        switch end {
        case .succeeded: "Done."
        case .concurrentReset: "Another of your devices changed your identity at the same time. Its identity stands; verify this device to continue."
        case .resetSuperseded: "Your identity was changed elsewhere before this finished. Nothing of yours was lost; try again."
        case .concurrentEditing: "Another app keeps changing your recovery settings. Close it and try again."
        case .recoveryCreatedElsewhere: "Recovery was already set up on another device. Enter that recovery key instead."
        case .concurrentRecoveryKeyChange: "Your recovery key was changed on another device meanwhile. Your new key was not used."
        case .crossSigningKeysNotHeld: "This device does not hold the keys this needs. Verify it or enter your recovery key first."
        case .secretsDoNotMatchIdentity: "That recovery key does not open your account's secrets."
        case .backupKeyUnavailable: "A key backup was created elsewhere and its key is not available here. Enter your recovery key."
        case .noIdentity: "Your account has no identity yet."
        case .backupVersionChanged: "The key backup changed while this ran. Look at the backup and try again."
        case .deviceSignatureNotVisible: "The server did not show this device as verified yet. Try again in a moment."
        case .consentRequired: "The key backup holds keys this Mac could not restore. Resetting it would lose them, so nothing was changed."
        case .backupDisabled: "Key backup is turned off, so the backup was not reset and the old backup stays in use. Turn key backup on and try again."
        case .publicationUnconfirmed:
            "The server accepted your new identity but kept showing the earlier one, so this did not finish. This Mac kept the new keys; try again in a few minutes."
        }
    }

    /// Why an action was refused.
    private static func refused(_ refusal: SecurityRefusal) -> String {
        switch refusal {
        case .recoveryNotLoaded: "Fabric has not loaded your recovery settings yet. Try again in a moment."
        case .recoveryKeyMalformed: "That is not a recovery key. Check for typing mistakes."
        case .recoveryInputWrong: "That does not open your account's recovery."
        case .recoverySecretsUseOtherKey: "That key is valid, but your secrets are protected by another key."
        case .noVerifierAvailable: "None of your devices can verify this one. Use your recovery key instead."
        case .peerUnknown: "Fabric does not know that device yet. Try again in a moment."
        case .keyFileRejected: "That file is not a key export. Choose the file you exported your message keys to."
        case .keyPassphraseWrong: "That passphrase doesn't open this key export. Type the passphrase it was exported with."
        case .noIdentity: "Your account has no identity yet."
        case .noKeptRecoveryKey: "There is no recovery key to show: it was confirmed or replaced."
        case .identityStillPublishing:
            "This Mac is still setting up its encryption keys, which recovery protects. Nothing was changed; try again in a minute. If this keeps happening, check the connection to your server."
        case .firstIdentityStillPublishing: "This Mac is still setting up its encryption keys. Nothing was changed; try again in a minute."
        case .identityCreatedElsewhere:
            "Another of your devices created your identity at the same time. Its identity stands; verify this device to continue."
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        }
    }

    /// Why an action failed.
    private static func failed(_ failure: SecurityFailure) -> String {
        switch failure {
        case .connection(let notice): AuthCopy.connection(notice)
        case .storage(.full): "Your disk is full."
        case .storage: "Fabric could not use its storage for this."
        case .file: "The file could not be read or written."
        case .accountRestricted(let restriction): AuthCopy.restricted(restriction)
        case .internalFault: "Something went wrong inside Fabric."
        case .importStopped(let stop, let counts): importStopped(stop, counts)
        }
    }

    /// What an import that stopped part-way says: why it stopped and how many keys it imported before, so the person
    /// knows the file can be imported again to finish (second audit F9).
    static func importStopped(_ stop: KeyImportStop, _ counts: KeyImportCounts) -> String {
        let why =
            switch stop {
            case .fileUnreadable: "the file could no longer be read"
            case .fileChanged: "the file changed while Fabric read it"
            }
        guard counts.imported + counts.held > 0 else {
            return "The import stopped because \(why). No key was imported; import the file again."
        }
        let merged = counts.imported + counts.held
        return "The import stopped because \(why). \(keys(merged)) \(merged == 1 ? "was" : "were") imported before it stopped; import the file again to finish."
    }
}

/// The sentences of the security pane's status lines.
nonisolated package enum SecurityPaneCopy {
    /// While the first read runs.
    package static let loading = "Checking your account's security…"
    /// An account with no identity.
    package static let noIdentity = "Your account has no cross-signing identity yet."
    /// This Mac is publishing its new identity (the silent bootstrap after sign-in), not confirmed yet (row K11).
    package static let settingUpIdentity = "Setting up your cross-signing identity…"
    /// The button that creates it.
    package static let createIdentity = "Create Identity"
    /// A device that is not verified.
    package static let unverified = "This device is not verified."
    /// A verified device.
    package static let verified = "This device is verified."
    /// An identity that changed elsewhere.
    package static let identityChanged = "Your account's identity changed. If you did not do this, do not trust new devices."
    /// The button that accepts the changed identity.
    package static let acknowledge = "Accept the New Identity"
    /// Recovery settings are not loaded yet.
    package static let recoveryLoading = "Loading your recovery settings…"
    /// Recovery is set up.
    package static let recoveryConfigured = "Recovery is set up."
    /// Recovery is not set up.
    package static let recoveryMissing = "Recovery is not set up. Without it, losing all your devices loses your encrypted messages."
    /// The button that picks a file.
    package static let chooseFile = "Choose File…"
    /// The suggested name of an export.
    package static let exportFileName = "fabric-room-keys.txt"
    /// The file's label in the key sheets.
    package static let fileLabel = "File"
    /// The Set Up Recovery sheet's title.
    package static let setUpRecoveryTitle = "Set up recovery"
    /// The Change Recovery Key sheet's title.
    package static let changeRecoveryKeyTitle = "Change recovery key"
    /// The Enter Recovery Key sheet's title, also the repair's.
    package static let enterRecoveryTitle = "Enter recovery key"
    /// The Export Keys sheet's title.
    package static let exportKeysTitle = "Export message keys"
    /// The Import Keys sheet's title.
    package static let importKeysTitle = "Import message keys"
    /// The Reset Key Backup sheet's title.
    package static let resetBackupTitle = "Reset key backup"
}
