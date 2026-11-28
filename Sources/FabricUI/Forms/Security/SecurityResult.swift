package import FabricAPI
package import FabricPresentation
package import FabricCore
package import FabricE2EE

/// What a security action produced when it succeeded.
nonisolated package enum SecurityCompletion: Sendable, Equatable {
    /// The action is done and has nothing to show.
    case done
    /// Recovery is set up; a random key is shown once, a passphrase-derived key shows nothing.
    case recoveryKeyCreated(RecoveryKeyText?)
    /// The recovery key this Mac made and keeps until the person confirms they saved it, shown again.
    case keptRecoveryKey(RecoveryKeyText)
    /// The person confirmed they saved the recovery key, which this Mac no longer keeps.
    case recoveryKeyConfirmed
    /// The recovery input unlocked the secrets.
    case recoveryUnlocked
    /// The recovery input was the key backup's own decryption key: it opens the current backup, which is now trusted and
    /// being restored (EI 1.26 `backupUntrusted`, "enter the recovery key (key match)"). Nothing was written to secret
    /// storage.
    case backupKeyAccepted
    /// Room keys were written to the file; `skipped` could not be read and are not in it.
    case exported(sessions: Int, skipped: Int = 0)
    /// The key file was read to its end: what became of each of its sessions.
    case imported(KeyImportCounts)
    /// A verification flow was started.
    case verificationStarted(FlowID)
    /// The user is no longer marked verified.
    case verificationWithdrawn
}

/// Why an action was refused before it changed anything: the input or the state does not allow it.
nonisolated package enum SecurityRefusal: Sendable, Equatable {
    /// Secret storage has not been loaded from the server yet; the pane waits instead of judging.
    case recoveryNotLoaded
    /// The recovery key is not a well-formed key.
    case recoveryKeyMalformed
    /// The recovery key or passphrase opens no key of the account.
    case recoveryInputWrong
    /// The input opens a key, but the account's secrets use another one.
    case recoverySecretsUseOtherKey
    /// No device can verify this one.
    case noVerifierAvailable
    /// The device or user to verify is not known yet.
    case peerUnknown
    /// The file is not a key export Fabric can read.
    case keyFileRejected
    /// The file is a key export, and the passphrase typed does not open it (or the file was altered since: the two read
    /// alike).
    case keyPassphraseWrong
    /// The account has no cross-signing identity, which the action needs.
    case noIdentity
    /// This Mac's new cross-signing identity was not published within the wait Set Up Recovery gives it
    /// (`SecurityGateway.identityWait`): recovery protects that identity's keys, so it cannot be made before them.
    case identityStillPublishing
    /// Create Identity waited for the identity this Mac is still publishing (the silent bootstrap after sign-in) and it
    /// was not published within the wait (`IdentityOperations.publishingWait`); nothing was sent (row K11).
    case firstIdentityStillPublishing
    /// Create Identity found the account's first identity published by another of its devices, which this Mac does not
    /// hold: that identity stands, and this Mac is verified with it instead; nothing was sent (row K11).
    case identityCreatedElsewhere
    /// This Mac keeps no recovery key to show: the person confirmed it, or a newer key replaced it.
    case noKeptRecoveryKey
    /// The account is not offered the action (a guest's cross-signing, recovery and backup, ES 1.4.7); nothing ran.
    case needsFullAccount(AccountAction)
}

/// Why an action failed after it was accepted.
nonisolated package enum SecurityFailure: Sendable, Equatable {
    /// A request failed.
    case connection(ConnectionNotice)
    /// The account's store could not be written or read.
    case storage(StoreUnavailability)
    /// The file could not be read or written.
    case file
    /// The server locked or suspended the account, so it refused the operation (`M_USER_LOCKED`, `M_USER_SUSPENDED`):
    /// which one, when the account's owner knows it (ES 1.4.5; CR-W12-72). The operation stays parked in the owner and
    /// resumes its journal once the restriction lifts.
    case accountRestricted(AccountRestriction?)
    /// A fault inside Fabric.
    case internalFault
    /// An import stopped part-way, after merging `importedBefore` (second audit F9): said with what it imported, never as
    /// a fault inside Fabric.
    case importStopped(KeyImportStop, importedBefore: KeyImportCounts)
}

/// How a security action ended: every action ends in exactly one of these, each typed (EI E7).
nonisolated package enum SecurityResult: Sendable, Equatable {
    /// It worked.
    case completed(SecurityCompletion)
    /// An identity operation ended in one of EI's terminal states other than success (concurrent reset, another
    /// client kept writing, missing keys, ...).
    case identityOperationEnded(IdentityOperationEnd)
    /// Resetting the key backup would lose `keysAtRisk` keys the old backup holds and this Mac could not restore (the
    /// server's count, EI 1.27, C73): nothing was changed, and the reset goes ahead only once the user accepts losing them
    /// (`SecurityActionState.followUp`).
    case consentRequired(keysAtRisk: Int64)
    /// The user cancelled an authentication prompt before anything changed.
    case cancelledByUser
    /// Refused before anything changed.
    case refused(SecurityRefusal)
    /// Failed after it was accepted.
    case failed(SecurityFailure)
    /// No answer within the action's deadline; whatever was started continues in the background.
    case timedOut

    /// The result in its normal form: a successful identity operation is a completed `done`.
    package var normalised: SecurityResult {
        if case .identityOperationEnded(.succeeded) = self {
            return .completed(.done)
        }
        return self
    }

    /// Whether the result holds a recovery key for the user to see: one just made, or the one this Mac keeps until they confirm it.
    package var showsRecoveryKey: Bool {
        switch normalised {
        case .completed(.recoveryKeyCreated(.some)), .completed(.keptRecoveryKey): true
        default: false
        }
    }

    /// Whether the action changed what it was asked to change.
    package var succeeded: Bool {
        if case .completed = normalised {
            return true
        }
        return false
    }
}

/// Why a key import stopped part-way.
nonisolated package enum KeyImportStop: Sendable, Equatable {
    /// The file could no longer be read.
    case fileUnreadable
    /// The file changed between the verifying pass and the importing pass.
    case fileChanged
}
