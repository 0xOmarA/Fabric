internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// Records the responses of `e2ee.identityOperation`'s remote steps inside fenced transactions: a check's read
/// joins its results (and decides after the last), a patch's reads and write move it through DC 13.2, and the
/// signature and backup requests move their phases on.
struct OperationRecording {
    /// The kind's context.
    let context: IdentityOperationContext

    /// Records `response` to `step`; the crash point that was due is spent.
    func record(
        _ step: IdentityOperationStep, _ response: IdentityOperationResponse, _ received: IdentityOperationPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        var payload = received
        payload.pendingCrash = .none
        let flow = OperationFlow(context: context)
        switch (step, response, payload.stage) {
        case (.publish, .published, .publishing):
            return try flow.advance(payload, in: &txn)
        case (.publish, .challenged(let challenge), .publishing):
            var challenged = payload
            challenged.authentication = payload.authentication.receiving(challenge)
            if case .awaitingUser = challenged.authentication {
                if payload.kind == .bootstrapCrossSigning {
                    // An identity may have been published meanwhile (the silent set-up's retry, another device): the
                    // account's own list is read again before anyone is asked for a password (`ExistingIdentity`).
                    _ = try DeviceTracker(creator: context.creator).markDirty([context.device.user], in: &txn)
                }
                Log.identity.notice("identity upload waits for interactive authentication")
            } else {
                Log.identity.info("identity upload answers an automatic authentication stage")
            }
            return .next(.authenticate, challenged)
        case (.query, .keys(let keys), .reading(let progress)):
            return try decide(progress, keys: keys, payload, in: &txn)
        case (.query, .keys(let keys), .signing(let signature)):
            return try confirmSignature(signature, keys: keys, payload, in: &txn)
        case (.fetch, .document(let copy), .reading(let progress)):
            return try read(.document(copy), progress, payload, in: &txn)
        case (.fetch, .document(let copy), .patching(let progress)):
            return try PatchSteps(context: context).fetched(copy, progress, payload, in: &txn)
        case (.put, .written, .patching):
            return .next(.verify, payload)
        case (.verify, .document(let copy), .patching(let progress)):
            return try PatchSteps(context: context).verified(copy, progress, payload, in: &txn)
        case (.sign, .signature(.uploaded), .signing):
            return .next(.query, payload)
        case (.sign, .signature(.refused), .signing):
            return try refused(payload, in: &txn)
        case (.backupRead, .version(let version), .reading(let progress)):
            return try read(.version(version), progress, payload, in: &txn)
        case (.backupRead, .version(let version), .backup(let backupStep)):
            return try BackupRecording(context: context).read(version, backupStep, payload, in: &txn)
        case (.backupWrite, .created(let version), .backup(.creating)):
            return try flow.advance(payload.updatingFacts { $0.backup.created = version }, in: &txn)
        case (.backupWrite, .versionUpdated, .backup(.signingWrite(let version, let attempts))):
            guard let seed = try OperationPreparation.masterSeed(of: payload, in: txn), let master = try? IdentitySigning.key(seed) else {
                return .failed(.localFault)
            }
            let signer = "ed25519:\(master.publicKey.base64)"
            return .next(.backupRead, payload.at(.backup(.signingConfirm(version.version, signer: signer, attempts: attempts))))
        case (.backupWrite, .deleted, .backup(.deleting)):
            if case .main(let step) = OperationFlow.phase(of: payload), step.phase == .deleteBackup(.abandonedVersion) {
                // The store still knows the deleted version as current; the read records the server's version again.
                try BackupVersionReads(creator: context.creator).request(in: &txn)
                Log.backup.notice("the backup version the reset made was deleted; the server's version is read again")
            }
            return try flow.advance(payload, in: &txn)
        default:
            return .failed(.localFault)
        }
    }

    /// One more read of a check: the next read, or the decision.
    private func read(_ result: CheckResult, _ progress: CheckProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .main(let step) = OperationFlow.phase(of: payload), case .check(let kind) = step.phase else {
            return .failed(.localFault)
        }
        let gathered = progress.adding(result)
        let reads = OperationChecks.reads(of: kind)
        if reads.indices.contains(gathered.results.count) {
            return .next(reads[gathered.results.count].step, payload.at(.reading(gathered)))
        }
        return try OperationChecks(context: context).decide(kind, results: gathered.results, keys: nil, payload, in: &txn)
    }

    /// The own-keys read, always a check's last: the decision with the full answer.
    private func decide(_ progress: CheckProgress, keys: DeviceKeysQueryResult, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .main(let step) = OperationFlow.phase(of: payload), case .check(let kind) = step.phase else {
            return .failed(.localFault)
        }
        return try OperationChecks(context: context).decide(kind, results: progress.results, keys: keys, payload, in: &txn)
    }

    /// A refused signature of this device. While a live upload may still publish its keys the server may simply not
    /// hold them yet (a signature an earlier build sent before they were published), so the refusal is a wait: the
    /// phase waits for the upload and plans the signature again (EI 1.12). A refusal of a device whose keys the server
    /// confirmed, or whose keys no upload is left to publish, ends the operation.
    private func refused(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        switch try DeviceKeysUpload.standing(in: txn) {
        case .inFlight:
            Log.identity.notice("this device's signature was refused while its device keys are unpublished; it waits for them")
            return .next(.drain, payload.at(.waiting))
        case .published, .stalled, .noAccount:
            Log.identity.notice("this device's signature by the self-signing key was refused")
            return try OperationFlow(context: context).end(payload, .deviceSignatureNotVisible, in: &txn)
        }
    }

    /// The read-back of this device's signature: on when `/keys/query` shows it; otherwise upload again, at most
    /// three read-backs.
    private func confirmSignature(
        _ signature: DeviceSignature, keys: DeviceKeysQueryResult, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        let own = context.device
        let signers = keys.devices[own.user]?[own.device]?.validValue?.signatures.signers ?? []
        let visible = signers.contains { entry in
            entry.userId == own.user && entry.signatures.entries.contains { "\($0.id.algorithm.wireValue):\($0.id.identifier)" == signature.signer }
        }
        guard visible else {
            let misses = signature.misses + 1
            guard misses < Self.missLimit else {
                Log.identity.notice("this device's signature by the self-signing key never appeared in /keys/query")
                return try OperationFlow(context: context).end(payload, .deviceSignatureNotVisible, in: &txn)
            }
            return .next(.sign, payload.at(.signing(DeviceSignature(body: signature.body, signer: signature.signer, misses: misses))))
        }
        return try OperationFlow(context: context).advance(payload, in: &txn)
    }

    /// Read-backs of a signature that may miss before the operation ends.
    static let missLimit: Int64 = 3
}

/// The backup version reads of the create, signature and resume paths (EI 1.27).
struct BackupRecording {
    /// The kind's context.
    let context: IdentityOperationContext

    /// A version read inside a backup request phase.
    func read(_ read: VersionRead, _ step: BackupStep, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        switch step {
        case .creating:
            if case .version(let current) = read, let ours = payload.facts.backup.publicKey, current.publicKey == ours {
                Log.backup.info("a lost backup create response is found by its public key")
                return try flow.advance(payload.updatingFacts { $0.backup.created = current.version }, in: &txn)
            }
            return .next(.backupWrite, payload)
        case .signingRead(let attempts):
            return try planSignature(read, attempts: attempts, payload, in: &txn)
        case .signingConfirm(let version, let signer, let attempts):
            if case .version(let current) = read, current.version == version, IdentitySigning.hasSignature(current.authData, user: context.device.user, signer: signer) {
                Log.backup.info("backup version carries this account's master signature")
                return try flow.advance(payload, in: &txn)
            }
            guard attempts + 1 < OperationRecording.missLimit else {
                Log.backup.notice("the master signature on the backup version did not appear; trust is re-added later")
                return try flow.advance(payload, in: &txn)
            }
            return .next(.backupRead, payload.at(.backup(.signingRead(attempts + 1))))
        case .signingWrite, .deleting:
            return .failed(.localFault)
        }
    }

    /// EI 1.27 trust by key match: the latest `auth_data`, re-read immediately before the `PUT`, gains only our
    /// signature; a version that changed or whose key we do not hold is left alone.
    private func planSignature(_ read: VersionRead, attempts: Int64, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard case .version(let current) = read, current.version == payload.facts.backup.signTarget,
            case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: txn), let key = current.publicKey,
            let published = try? Curve25519PublicKey(base64: key), published.bytes == held.publicKey,
            let seed = try OperationPreparation.masterSeed(of: payload, in: txn),
            let signed = try? IdentitySigning.addingMasterSignature(to: current.authData, user: context.device.user, master: seed)
        else {
            Log.backup.notice("backup version not signed: it changed, or its key is not held")
            return try flow.advance(payload, in: &txn)
        }
        if IdentitySigning.hasSignature(current.authData, user: context.device.user, signer: signed.signer) {
            return try flow.advance(payload, in: &txn)
        }
        let updated = ServerBackupVersion(version: current.version, algorithm: current.algorithm, authData: signed.authData, count: current.count)
        return .next(.backupWrite, payload.at(.backup(.signingWrite(updated, attempts: attempts))))
    }
}
