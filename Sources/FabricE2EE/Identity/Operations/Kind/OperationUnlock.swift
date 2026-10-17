internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The checks that open secrets with a key the user entered (EI 1.24, 1.25, 1.27): `adoptIdentity`'s
/// adoption of the published identity and the backup key, and `enableBackup`'s key for a version another device
/// created.
///
/// A secret is kept only when it derives the published key of its role (a cross-signing seed its Ed25519 key,
/// the backup key the version's Curve25519 public key), so a stale copy under the entered key is never
/// adopted (C70). Kept keys are stored with source `secretStorage`.
struct OperationUnlock {
    /// The kind's context.
    let context: IdentityOperationContext

    /// `adoptIdentity`: the documents of `SecretName.held` in order, then the own keys.
    func decide(_ results: [CheckResult], keys: DeviceKeysQueryResult?, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard let keys, let target = payload.facts.target, case .secretStorageKey(let key) = try IdentityJournal.material(of: payload.operation, in: txn)
        else {
            return .failed(.localFault)
        }
        let own = context.device.user
        let published: [CrossSigningRole: String?] = [
            .master: Self.ed25519(keys.masterKeys[own]?.validValue), .selfSigning: Self.ed25519(keys.selfSigningKeys[own]?.validValue),
            .userSigning: Self.ed25519(keys.userSigningKeys[own]?.validValue),
        ]
        var adopted: [CrossSigningRole: AdoptedKey] = [:]
        for role in CrossSigningRole.allCases {
            guard let publishedKey = published[role] ?? nil, let entry = entry(results, secret: role.secretName, under: target),
                let material = try? SecretStorageCrypto.decrypt(entry, as: role.secretName, key: key),
                let derived = try? IdentitySigning.key(material).publicKey, derived.base64 == publishedKey
            else {
                continue
            }
            adopted[role] = AdoptedKey(material: material, publicKey: derived.bytes)
        }
        guard !adopted.isEmpty else {
            Log.identity.notice("the entered key opens no secret that derives the published identity")
            return try flow.end(payload, .secretsDoNotMatchIdentity, in: &txn)
        }
        try CrossSigningKeys.store(
            ListedCrossSigningKeys(
                master: keys.masterKeys[own]?.validValue, selfSigning: keys.selfSigningKeys[own]?.validValue,
                userSigning: keys.userSigningKeys[own]?.validValue),
            of: own, nid: try txn.intern(own), in: &txn)
        for (role, key) in adopted.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            try PrivateKeyStore.store(key.material, as: role.privateKeyUsage, publicKey: key.publicKey, source: .secretStorage, in: &txn)
        }
        if let master = adopted[.master], let publicKey = try? Ed25519PublicKey(validating: master.publicKey) {
            try IdentityPins.markVerified(own, master: publicKey, in: &txn)
        }
        var next = payload
        if case .known(let version) = try BackupVersionReading.current(in: txn),
            let backupKey = try adoptBackupKey(results, under: target, key: key, matching: version, in: &txn)
        {
            try context.backupJobs.startRestore(of: version.version, in: &txn)
            if adopted[.master] != nil {
                next.facts.backup.signTarget = version.version
            }
            Log.backup.info("backup key adopted from secret storage: \(backupKey, privacy: .public)")
        }
        Log.identity.info("identity adopted from secret storage: \(adopted.count, privacy: .public) keys")
        return try flow.advance(next, in: &txn)
    }

    /// `enableBackup`: the winning version's key from `m.megolm_backup.v1` under the entered default key. The winner
    /// writes that key only after its own read-back (its step 8 follows our step 6 by a few requests), so a read
    /// that finds no copy opening the winner's version pauses and reads again (`WinnerKeyWait`); only after the last
    /// read does the operation end `backupKeyUnavailable` (EI 1.27, C73: both devices end on the one version).
    func winnerKey(_ copy: DocumentCopy, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        let winner: ServerBackupVersion
        switch payload.facts.backup.winner {
        case .some(.theirs(let version)), .some(.existing(let version)): winner = version
        case .some(.ours), .none: return .failed(.localFault)
        }
        guard case .backup(_, .key(let key)) = try IdentityJournal.material(of: payload.operation, in: txn), let target = payload.facts.target,
            case .some(.copy(let entry)) = SecretEntries(content: copy.object).entries[target],
            let material = try? SecretStorageCrypto.decrypt(entry, as: .megolmBackupV1, key: key),
            let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, let published = winner.publicKey,
            derived.base64 == published
        else {
            let looks = payload.facts.backup.winnerKeyLooks + 1
            guard looks < context.winnerKeyWait.looks else {
                Log.backup.notice("the winning backup version's key is not in secret storage under the entered key")
                return try flow.end(payload, .backupKeyUnavailable, in: &txn)
            }
            Log.backup.info("the winning backup version's key is not in secret storage yet; reading it again (\(looks, privacy: .public))")
            return .next(.drain, payload.updatingFacts { $0.backup.winnerKeyLooks = looks }.at(.waiting))
        }
        try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: derived.bytes, source: .secretStorage, in: &txn)
        try context.backupJobs.adopt(AdoptedBackupVersion(version: winner.version, authData: winner.authData), in: &txn)
        return try flow.advance(payload, in: &txn)
    }

    /// `enableBackup` step 9 (EI 1.27): after its key write, the version it created is still current and the copy in
    /// `m.megolm_backup.v1` under the default key opens it: on. A device that lost late may have overwritten that copy
    /// with its own key before it read the later version; the key is then stored again (at most five rounds, DC
    /// 13.2's bound), so the version that stays current is the one secret storage opens. A later version current
    /// in place of ours: ours lost late and yields to it.
    func backupKeyStored(_ read: VersionRead, _ copy: DocumentCopy, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard case .some(.ours(let created)) = payload.facts.backup.winner, let ours = payload.facts.backup.publicKey, let target = payload.facts.target,
            case .backup(_, .key(let key)) = try IdentityJournal.material(of: payload.operation, in: txn)
        else {
            return .failed(.localFault)
        }
        let current: ServerBackupVersion
        switch read {
        case .none: return try flow.end(payload, .backupVersionChanged, in: &txn)
        case .version(let version): current = version
        }
        guard current.version == created else {
            return try flow.yieldLate(to: current, payload, in: &txn)
        }
        if case .some(.copy(let entry)) = SecretEntries(content: copy.object).entries[target],
            let material = try? SecretStorageCrypto.decrypt(entry, as: .megolmBackupV1, key: key),
            let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, derived.base64 == ours
        {
            return try flow.advance(payload, in: &txn)
        }
        let rounds = payload.facts.overwriteRounds + 1
        guard rounds < PatchSteps.roundLimit, let index = OperationFlow.phaseIndex(.patches(.storeBackupKey, resume: .refetch, onPrecondition: .fault), in: payload.kind)
        else {
            return try flow.end(payload, .concurrentEditing, in: &txn)
        }
        Log.backup.notice("the backup key in secret storage was overwritten after ours; storing it again")
        return try flow.jump(to: index, payload.updatingFacts { $0.overwriteRounds = rounds }, in: &txn)
    }

    /// Stores the backup key under `target` when it derives `version`'s public key; returns the version adopted.
    private func adoptBackupKey(
        _ results: [CheckResult], under target: SecretStorageKeyId, key: SecretStorageKey, matching version: HeldBackupVersion,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> String? {
        guard let entry = entry(results, secret: .megolmBackupV1, under: target),
            let material = try? SecretStorageCrypto.decrypt(entry, as: .megolmBackupV1, key: key),
            let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, derived.base64 == version.authData.publicKey
        else {
            return nil
        }
        try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: derived.bytes, source: .secretStorage, in: &txn)
        return version.version.rawValue
    }

    /// The entry of `secret` under `target` among the documents read in `SecretName.held` order.
    private func entry(_ results: [CheckResult], secret: SecretName, under target: SecretStorageKeyId) -> EncryptedSecret? {
        guard let offset = SecretName.held.firstIndex(of: secret), results.indices.contains(offset), case .document(let copy) = results[offset],
            case .some(.copy(let entry)) = SecretEntries(content: copy.object).entries[target]
        else {
            return nil
        }
        return entry
    }

    /// A cross-signing key object's Ed25519 public key.
    private static func ed25519(_ object: CrossSigningKeyObject?) -> String? {
        object?.keys.entries.first { $0.id.algorithm == .ed25519 }?.value
    }
}

/// A private key adopted from secret storage with its derived public key. Unloggable: it holds the key.
private struct AdoptedKey: Sendable, CustomReflectable {
    /// The key.
    let material: PrivateKeyMaterial
    /// The derived public key's bytes.
    let publicKey: [UInt8]

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}
