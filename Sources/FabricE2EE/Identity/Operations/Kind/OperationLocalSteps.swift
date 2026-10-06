internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The local steps of `e2ee.identityOperation`: entering a phase (`plan`), the UIA park, the patch merge, the
/// wait on the backup jobs, the rebase target of a possibly sent write (`resume`) and the end.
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
                return .next(first.step, payload.at(.reading(CheckProgress(results: []))))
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
                guard try BackupProgressRows.eligibleSessions(in: txn) > 0 else {
                    return try flow.advance(payload, in: &txn)
                }
                return .next(.drain, payload.at(.waiting))
            case .finish:
                return try flow.end(payload, payload.facts.pendingEnd ?? .succeeded, in: &txn)
            }
        }
    }

    /// Signs this device with the self-signing key the operation generated or adopted; without one there is
    /// nothing to sign.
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
        guard case .found(let account) = try OlmAccountStore.account(in: txn),
            let signature = try? IdentitySigning.deviceSignature(of: context.device, deviceKeys: account.deviceKeys, selfSigning: seed)
        else {
            return .failed(.localFault)
        }
        return .next(.sign, payload.at(.signing(signature)))
    }

    /// The version a delete removes, when there is one.
    private func deleteBackup(_ which: BackupDeletion, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let backup = payload.facts.backup
        switch (which, backup.winner, backup.created, backup.before) {
        case (.ourLosingVersion, .some(.theirs), .some(let created), _):
            return .next(.backupWrite, payload.at(.backup(.deleting(created))))
        case (.previousVersion, _, let created, .some(.version(let previous))) where previous.version != created:
            guard payload.facts.target != nil || payload.facts.seenDefault == DefaultKeyName.none else {
                Log.backup.notice("the replaced backup version stays: secret storage still holds its key and no default key was entered")
                return try OperationFlow(context: context).advance(payload, in: &txn)
            }
            return .next(.backupWrite, payload.at(.backup(.deleting(previous.version))))
        default:
            return try OperationFlow(context: context).advance(payload, in: &txn)
        }
    }

    /// `resetBackup` step 1: the full restore of the old version, unless the user consented to the loss.
    private func awaitRestore(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .resetBackup(.restoreFirst) = payload.kind, case .some(.version(let old)) = payload.facts.backup.before else {
            return try OperationFlow(context: context).advance(payload, in: &txn)
        }
        switch try BackupProgressRows.restoreFinished(of: old.version, in: txn) {
        case .finished:
            return try OperationFlow(context: context).advance(payload, in: &txn)
        case .notStarted:
            Log.backup.info("backup reset restores the old version first")
            try context.backupJobs.startRestore(of: old.version, in: &txn)
            return .next(.drain, payload.at(.waiting))
        case .running:
            return .next(.drain, payload.at(.waiting))
        }
    }

    /// After the readiness wait: on once the rows show the condition, otherwise wait again.
    private func drain(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .main(let step) = OperationFlow.phase(of: payload) else {
            return .failed(.localFault)
        }
        switch step.phase {
        case .awaitRestore:
            guard case .some(.version(let old)) = payload.facts.backup.before else {
                return .failed(.localFault)
            }
            guard try BackupProgressRows.restoreFinished(of: old.version, in: txn) == .finished else {
                return .next(.drain, payload)
            }
            return try OperationFlow(context: context).advance(payload, in: &txn)
        case .awaitUploads:
            guard try BackupProgressRows.eligibleSessions(in: txn) == 0 else {
                return .next(.drain, payload)
            }
            return try OperationFlow(context: context).advance(payload, in: &txn)
        case .prepareIdentity, .prepareSecretStorage, .prepareBackup, .publishIdentity, .check, .patches, .signDevice, .signBackup,
            .createBackup, .deleteBackup, .adoptBackup, .finish:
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
