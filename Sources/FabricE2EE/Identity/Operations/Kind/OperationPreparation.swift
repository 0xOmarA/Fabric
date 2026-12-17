internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
package import FabricStore
internal import FabricWork
internal import os

/// The local phases that turn sealed material into frozen facts (EI 1.28 step 1, EI 1.27 "Creating a
/// version"), and the local adoption of a created backup version.
///
/// Each runs once per operation, in one transaction, and its output is committed before the first request
/// that uses it, so every retry sends the same signed objects and the same key description.
struct OperationPreparation {
    /// The kind's context.
    let context: IdentityOperationContext

    /// The ID of the new key N an operation makes: the one `PreparedIdentityOperation` chose with N, which `start` put in
    /// the payload as its target (so the pane holds N with its ID before anything is written), or a new one for a payload
    /// started before the ID was chosen there.
    private static func newKeyId(of payload: IdentityOperationPayload) -> SecretStorageKeyId {
        payload.facts.target ?? SecretStorageKeyId.generate()
    }

    /// The signed identity upload (bootstrap, reset) and, for a reset, the new key N's ID and description.
    func identity(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        var next = payload
        switch try IdentityJournal.material(of: payload.operation, in: txn) {
        case .crossSigning(let seeds):
            guard let identity = try? IdentitySigning.identityUpload(for: context.device.user, seeds: seeds) else {
                return .failed(.localFault)
            }
            next.facts.identity = identity
        case .reset(let seeds, let key):
            guard let identity = try? IdentitySigning.identityUpload(for: context.device.user, seeds: seeds),
                let description = try? SecretStorageCrypto.describe(key, derivation: .random)
            else {
                return .failed(.localFault)
            }
            let id = Self.newKeyId(of: payload)
            next.facts.identity = identity
            next.facts.newKey = NewKeyFacts(id: id, description: description)
            next.facts.target = id
        case .empty, .secretStorageKey, .backup:
            return .failed(.localFault)
        }
        return try OperationFlow(context: context).advance(next, in: &txn)
    }

    /// The precondition of every secret-storage write (secret storage is never written without the
    /// cross-signing secrets, EI 1.26) and the new key's ID and description.
    func secretStorage(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard try Self.holdsPublishedCrossSigning(context.device, in: txn) else {
            return try flow.end(payload, .crossSigningKeysNotHeld, in: &txn)
        }
        guard case .secretStorageKey(let key) = try IdentityJournal.material(of: payload.operation, in: txn) else {
            return .failed(.localFault)
        }
        var next = payload
        switch payload.kind {
        case .setupRecovery(let choice), .changeRecoveryKey(.newKey(let choice)):
            guard let description = try? SecretStorageCrypto.describe(key, derivation: choice.derivation) else {
                return .failed(.localFault)
            }
            let id = Self.newKeyId(of: payload)
            next.facts.newKey = NewKeyFacts(id: id, description: description)
            next.facts.target = id
        case .changeRecoveryKey(.currentDefault):
            guard payload.facts.target != nil else {
                return .failed(.localFault)
            }
        case .bootstrapCrossSigning, .adoptIdentity, .adoptBackupKey, .enableBackup, .disableBackup, .resetBackup, .resetIdentity,
            .removeOtherCopies:
            return .failed(.localFault)
        }
        return try flow.advance(next, in: &txn)
    }

    /// The new backup key's public half and the `auth_data` signed by the master key (when held) and this
    /// device (EI 1.27).
    func backup(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .backup(let backupKey, _) = try IdentityJournal.material(of: payload.operation, in: txn),
            let publicKey = try? Curve25519PrivateKey(secret: backupKey.secret).publicKey.base64,
            case .found(let account) = try OlmAccountStore.account(in: txn),
            let authData = try? IdentitySigning.backupAuthData(
                publicKey: publicKey, own: context.device, master: try Self.masterSeed(of: payload, in: txn), deviceKey: account.secrets.signingKey)
        else {
            return .failed(.localFault)
        }
        let next = payload.updatingFacts { facts in
            facts.backup.publicKey = publicKey
            facts.backup.authData = authData
        }
        return try OperationFlow(context: context).advance(next, in: &txn)
    }

    /// The version uploads go to from now on: our created version (its key held from now on), or, for a
    /// replacement that lost to a concurrent device, the end.
    func adoptBackup(_ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        switch payload.facts.backup.winner {
        case .some(.ours(let version)):
            guard case .backup(let backupKey, _) = try IdentityJournal.material(of: payload.operation, in: txn),
                let publicKey = try? Curve25519PrivateKey(secret: backupKey.secret).publicKey, let authData = payload.facts.backup.authData
            else {
                return .failed(.localFault)
            }
            try PrivateKeyStore.store(backupKey, as: .backupDecryption, publicKey: publicKey.bytes, source: .generatedHere, in: &txn)
            try context.backupJobs.adopt(AdoptedBackupVersion(version: version, authData: authData), in: &txn)
            Log.backup.info("backup version created and adopted")
            return try flow.advance(payload, in: &txn)
        case .some(.theirs):
            if case .resetBackup = payload.kind {
                return try flow.end(payload, .backupVersionChanged, in: &txn)
            }
            return try flow.advance(payload, in: &txn)
        case .some(.existing):
            return try flow.advance(payload, in: &txn)
        case .none:
            return .failed(.localFault)
        }
    }

    /// The master key's seed the operation may sign with: the one it generated, or a held one that derives the
    /// published master key.
    static func masterSeed<Source: ReadableTransaction & ~Copyable>(of payload: IdentityOperationPayload, in source: borrowing Source)
        throws(StoreFailure) -> PrivateKeyMaterial?
    {
        switch try IdentityJournal.material(of: payload.operation, in: source) {
        case .crossSigning(let seeds), .reset(let seeds, _):
            return seeds.master
        case .empty, .secretStorageKey, .backup:
            guard case .found(let held) = try PrivateKeyStore.key(.master, in: source) else {
                return nil
            }
            return held.material
        }
    }

    /// Whether this device holds all three cross-signing private keys and each derives the published key.
    static func holdsPublishedCrossSigning(_ own: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(own.user) else {
            return false
        }
        for role in CrossSigningRole.allCases {
            guard case .found(let held) = try PrivateKeyStore.key(role.privateKeyUsage, in: txn),
                case .found(let published) = try CrossSigningKeys.key(role, of: nid, in: txn), published.validity == .valid,
                published.publicKey == held.publicKey
            else {
                return false
            }
        }
        return true
    }
}

/// Whether this Mac can write secret storage now (Set Up Recovery, a new recovery key): `OperationPreparation.secretStorage`
/// needs the account's cross-signing keys held here and published. Right after a new account's sign-in they are neither
/// until the silent bootstrap publishes the identity (`CrossSigningDriver`, after this device's keys are uploaded and the
/// own keys read), so a Set Up Recovery started at once must wait for it instead of ending `crossSigningKeysNotHeld`.
///
/// ```swift
/// switch try SecretStorageReadiness.of(own, in: snapshot) { case .ready, .identityNotHeld: start(); case .waitingForIdentity: wait() }
/// ```
package enum SecretStorageReadiness: Sendable, Equatable {
    /// The keys are held and published: secret storage can be written.
    case ready
    /// The account has a published identity whose keys this Mac does not hold: only verifying this Mac or entering the
    /// recovery key changes that, waiting does not.
    case identityNotHeld
    /// No identity is published yet (or the own keys were never read), or this Mac's own operation published one it has
    /// not confirmed yet: the silent bootstrap or that operation makes it this Mac's.
    case waitingForIdentity

    /// Where `own` stands in `snapshot`: the keys `OperationPreparation.secretStorage` requires (every cross-signing key
    /// held here and published with the same public key), a published master this Mac does not hold, or neither.
    package static func of(_ own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SecretStorageReadiness {
        guard case .interned(let nid) = try snapshot.lookup(own.user) else {
            return .waitingForIdentity
        }
        var holdsEvery = true
        for role in CrossSigningRole.allCases {
            guard case .found(let held) = try PrivateKeyStore.key(role.privateKeyUsage, in: snapshot),
                case .found(let published) = try CrossSigningKeys.key(role, of: nid, in: snapshot), published.validity == .valid,
                published.publicKey == held.publicKey
            else {
                holdsEvery = false
                break
            }
        }
        if holdsEvery {
            return .ready
        }
        guard case .found(let master) = try CrossSigningKeys.key(.master, of: nid, in: snapshot), master.validity == .valid else {
            return .waitingForIdentity
        }
        // This Mac's own identity operation may have uploaded the keys and not yet confirmed them (EI 1.28 step 3):
        // until it does, they are held only in its material, and the identity is this Mac's in a moment, not another's.
        if case .pending = try IdentityJournal.unpublishedIdentity(in: snapshot) {
            return .waitingForIdentity
        }
        return .identityNotHeld
    }
}
