internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The local steps of `e2ee.identityOperation`: entering a phase (`plan`), the UIA park, the patch merge, the
/// waits on the backup jobs and on this device's key upload, the rebase target of a possibly sent write (`resume`)
/// and the end.
struct OperationLocalSteps {
    /// The kind's context.
    let context: IdentityOperationContext

    /// Runs `step`.
    func run(_ step: IdentityOperationStep, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        switch step {
        case .plan:
            return try plan(payload, in: &txn)
        case .authenticate:
            if case .awaitingUser = payload.authentication {
                return .park(.interactiveAuthRequired)
            }
            return .next(.publish, payload.at(.publishing))
        case .merge:
            guard case .patching(let progress) = payload.stage else {
                return .failed(.localFault)
            }
            return try PatchSteps(context: context).merged(progress, payload, in: &txn)
        case .drain:
            return try drain(payload, in: &txn)
        case .resume:
            return try resume(payload, in: &txn)
        case .finish:
            return try OperationFlow(context: context).end(payload, payload.facts.pendingEnd ?? .succeeded, in: &txn)
        case .publish, .query, .fetch, .put, .verify, .sign, .backupRead, .backupWrite:
            return .failed(.localFault)
        }
    }

    /// Enters the current phase: plans it, skips it, or names its first request.
    private func plan(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        switch OperationFlow.phase(of: payload) {
        case .beyond:
            return .failed(.localFault)
        case .compensation(let step):
            return .next(.fetch, payload.at(.patching(PatchProgress(patches: step.patches, index: 0, document: .unfetched, rounds: 0))))
        case .main(let step):
            switch step.phase {
            case .prepareIdentity:
                return try OperationPreparation(context: context).identity(payload, in: &txn)
            case .prepareSecretStorage:
                return try OperationPreparation(context: context).secretStorage(payload, in: &txn)
            case .prepareBackup:
                return try OperationPreparation(context: context).backup(payload, in: &txn)
            case .publishIdentity:
                if case .awaitingUser = payload.authentication {
                    return .next(.authenticate, payload.at(.publishing))
                }
                return .next(.publish, payload.at(.publishing))
            case .check(let kind):
                guard !OperationChecks.isSkipped(kind, for: payload), let first = OperationChecks.reads(of: kind).first else {
                    return try flow.advance(payload, in: &txn)
                }
                var entered = payload
                if kind == .replacedKeysHeld {
                    entered = try OperationChecks.enteringReplacedKeysHeld(payload, in: txn)
                }
                return .next(first.step, entered.at(.reading(CheckProgress(results: []))))
            case .patches(let group, _, _):
                let material = try IdentityJournal.material(of: payload.operation, in: txn)
                switch try PatchPlanner.plan(group, for: payload, material: material, in: txn) {
                case .fault:
                    return .failed(.localFault)
                case .patches(let patches) where patches.isEmpty:
                    return try flow.advance(payload, in: &txn)
                case .patches(let patches):
                    let recorded = payload.updatingFacts { facts in
                        facts.planned += patches.filter { !facts.planned.contains($0) }
                    }
                    return .next(.fetch, recorded.at(.patching(PatchProgress(patches: patches, index: 0, document: .unfetched, rounds: 0))))
                }
            case .signDevice:
                return try signDevice(payload, in: &txn)
            case .signBackup:
                guard payload.facts.backup.signTarget != nil, try OperationPreparation.masterSeed(of: payload, in: txn) != nil else {
                    return try flow.advance(payload, in: &txn)
                }
                return .next(.backupRead, payload.at(.backup(.signingRead(0))))
            case .createBackup:
                guard payload.facts.backup.winner == nil, let authData = payload.facts.backup.authData else {
                    return try flow.advance(payload, in: &txn)
                }
                return .next(.backupWrite, payload.at(.backup(.creating(authData))))
            case .deleteBackup(let which):
                return try deleteBackup(which, payload, in: &txn)
            case .adoptBackup:
                return try OperationPreparation(context: context).adoptBackup(payload, in: &txn)
            case .awaitRestore:
                return try awaitRestore(payload, in: &txn)
            case .awaitUploads:
                return try awaitUploads(payload, in: &txn)
            case .finish:
                return try flow.end(payload, payload.facts.pendingEnd ?? .succeeded, in: &txn)
            }
        }
    }

    /// Signs this device with the self-signing key the operation generated or adopted; without one there is
    /// nothing to sign. The signature is never planned before the server confirmed this device's keys (EI 1.12:
    /// `deviceKeysPublished` comes first): a server that holds no keys for the device refuses it, so while a live
    /// upload may still publish them the phase waits (`drain`, woken by the upload's record or end) and is planned
    /// again; when none can, it ends `deviceSignatureNotVisible` without a request, so its lane moves on.
    private func signDevice(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let seed: PrivateKeyMaterial
        switch try IdentityJournal.material(of: payload.operation, in: txn) {
        case .crossSigning(let seeds), .reset(let seeds, _):
            seed = seeds.selfSigning
        case .empty, .secretStorageKey, .backup:
            guard case .found(let held) = try PrivateKeyStore.key(.selfSigning, in: txn) else {
                return try OperationFlow(context: context).advance(payload, in: &txn)
            }
            seed = held.material
        }
        switch try DeviceKeysUpload.standing(in: txn) {
        case .published:
            break
        case .inFlight:
            Log.identity.info("this device's signature waits until its device keys are published")
            return .next(.drain, payload.at(.waiting))
        case .stalled:
            Log.identity.notice("this device's keys are unpublished and no upload is live; its signature is not sent")
            return try OperationFlow(context: context).end(payload, .deviceSignatureNotVisible, in: &txn)
        case .noAccount:
            return .failed(.localFault)
        }
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            return .failed(.localFault)
        }
        guard let signature = try? IdentitySigning.deviceSignature(of: context.device, deviceKeys: account.deviceKeys, selfSigning: seed) else {
            return .failed(.localFault)
        }
        return .next(.sign, payload.at(.signing(signature)))
    }

    /// The version a delete removes, when there is one. The replaced version goes once its key step landed, also when
    /// the user went on without the recovery key: that step then removed every copy of the backup key, the replaced
    /// version's included, so nothing in secret storage opens it any more and every key it held is in the new version.
    private func deleteBackup(_ which: BackupDeletion, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let backup = payload.facts.backup
        switch (which, backup.winner, backup.created, backup.before) {
        case (.ourLosingVersion, .some(.theirs), .some(let created), _):
            return .next(.backupWrite, payload.at(.backup(.deleting(created))))
        case (.previousVersion, _, let created, .some(.version(let previous))) where previous.version != created:
            return .next(.backupWrite, payload.at(.backup(.deleting(previous.version))))
        default:
            return try OperationFlow(context: context).advance(payload, in: &txn)
        }
    }

    /// `resetBackup` step 1: a full restore of the old version made for this reset, unless the user consented to the
    /// loss. A restore that finished earlier does not count: keys another device uploaded since then would be lost
    /// (C73), so the restore starts afresh. When nothing can restore the old version (no held key opens it, or the
    /// store does not know it as the current version) there is nothing to wait for, and the keys-held check that
    /// follows asks for consent. A store that knows no room has none to restore: the restart seeds no row, and the
    /// wait reads that version as finished (`BackupProgressRows.restoreProgress`). The wait also ends once the store
    /// stops knowing the old version as current while its rooms are pending (another device replaced or deleted it):
    /// the restore job never fetches them then, and the keys-held check that follows reads the server's version and
    /// ends the reset `backupVersionChanged`, so the account-security lane is never held by a restore nothing runs.
    private func awaitRestore(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .resetBackup(.restoreFirst) = payload.kind, case .some(.version(let old)) = payload.facts.backup.before else {
            return try OperationFlow(context: context).advance(payload, in: &txn)
        }
        guard try Self.heldKeyOpens(old, in: txn), try BackupProgressRows.isCurrent(old.version, in: txn) else {
            Log.backup.notice("backup reset cannot restore the old version: its key is not held or it is not the stored version")
            return try OperationFlow(context: context).advance(payload, in: &txn)
        }
        Log.backup.info("backup reset restores the old version first")
        try context.backupJobs.startRestore(of: old.version, in: &txn)
        return .next(.drain, payload.at(.waiting))
    }

    /// `resetBackup` step 8: on to the key step once no stored session waits for upload to the version the reset adopted,
    /// otherwise wait (`drain`, woken by every commit). The wait ends, and so does the reset, once nothing would upload
    /// those sessions to it any more, so the account-security lane is never held by an upload nothing runs: the store no
    /// longer knows the version as current (another device replaced or deleted it, and a version read recorded that) or
    /// the upload job paused after `M_WRONG_ROOM_KEYS_VERSION` or on a trust that allows no upload, which end it
    /// `backupVersionChanged`; or the user turned backup off (another device, or a reset started with backup off), which
    /// ends it `backupDisabled`. Nothing was deleted or stored then: the old version stays, and so does its key in
    /// `m.megolm_backup.v1`. A change the store has not recorded is the key step's check to find, which reads the version.
    private func awaitUploads(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard case .some(.ours(let adopted)) = payload.facts.backup.winner else {
            return .failed(.localFault)
        }
        switch try BackupProgressRows.uploadDrain(to: adopted, own: context.device, in: txn) {
        case .waiting:
            return .next(.drain, payload.at(.waiting))
        case .drained:
            return try flow.advance(payload, in: &txn)
        case .paused(.disabledByPreference):
            Log.backup.notice("backup reset ends: backup was turned off before every key reached the new version")
            return try flow.end(payload, .backupDisabled, in: &txn)
        case .versionNotCurrent, .paused(.noVersion), .paused(.versionToReadAgain), .paused(.notTrusted):
            Log.backup.notice("backup reset ends: nothing uploads to the new version any more (it is no longer current or not trusted)")
            return try flow.end(payload, .backupVersionChanged, in: &txn)
        }
    }

    /// Whether the held backup key derives `version`'s public key.
    private static func heldKeyOpens(_ version: ServerBackupVersion, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: txn), let key = version.publicKey,
            let published = try? Curve25519PublicKey(base64: key)
        else {
            return false
        }
        return published.bytes == held.publicKey
    }

    /// After the readiness wait: on once the rows show the condition, otherwise wait again; after the pause of
    /// `enableBackup`'s step 6, its check reads `m.megolm_backup.v1` again; the device signature is planned again once
    /// no upload of this device's keys is in flight (published, or none left to publish them, which the plan ends).
    /// The restore of the old version is waited on while the restore job still fetches its rooms: once none is left,
    /// or once the store no longer knows that version as current, the keys-held check follows. The upload to the new
    /// version is waited on while the upload job still uploads to it (`awaitUploads`).
    private func drain(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .main(let step) = OperationFlow.phase(of: payload) else {
            return .failed(.localFault)
        }
        switch step.phase {
        case .signDevice:
            switch try DeviceKeysUpload.standing(in: txn) {
            case .inFlight:
                return .next(.drain, payload)
            case .published, .stalled, .noAccount:
                return .next(.plan, payload.entering(payload.position))
            }
        case .awaitRestore:
            guard case .some(.version(let old)) = payload.facts.backup.before else {
                return .failed(.localFault)
            }
            switch try BackupProgressRows.restoreProgress(of: old.version, in: txn) {
            case .notStarted, .running:
                return .next(.drain, payload)
            case .versionNotCurrent:
                Log.backup.notice("the backup version a reset restores first is no longer the stored version; its restore ends unfinished")
            case .finished:
                break
            }
            return try OperationFlow(context: context).advance(payload, in: &txn)
        case .awaitUploads:
            return try awaitUploads(payload, in: &txn)
        case .check(.winnerKey):
            return .next(.plan, payload.entering(payload.position))
        case .prepareIdentity, .prepareSecretStorage, .prepareBackup, .publishIdentity, .check, .patches, .signBackup, .createBackup,
            .deleteBackup, .adoptBackup, .finish:
            return .failed(.localFault)
        }
    }

    /// Where a possibly sent write resumes: the check its phase resumes from, or a fresh fetch of its document;
    /// a backup create or signature reads the version again first; a delete is sent again.
    private func resume(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        switch (payload.stage, OperationFlow.phase(of: payload)) {
        case (.patching(let progress), .main(let step)):
            guard case .patches(_, let resume, _) = step.phase else {
                return .failed(.localFault)
            }
            switch resume {
            case .refetch:
                return .next(.fetch, payload.at(.patching(progress.at(.unfetched))))
            case .check(let number):
                guard let index = OperationFlow.checkIndex(numbered: number, in: payload.kind) else {
                    return .failed(.localFault)
                }
                Log.identity.info("identity operation write resumes from its check step \(number, privacy: .public)")
                return try OperationFlow(context: context).jump(to: index, payload, in: &txn)
            }
        case (.patching(let progress), .compensation):
            return .next(.fetch, payload.at(.patching(progress.at(.unfetched))))
        case (.backup(.creating), _):
            return .next(.backupRead, payload)
        case (.backup(.signingWrite), _), (.backup(.signingConfirm), _):
            return .next(.backupRead, payload.at(.backup(.signingRead(0))))
        case (.backup(.deleting), _):
            return .next(.backupWrite, payload)
        default:
            return .failed(.localFault)
        }
    }
}
