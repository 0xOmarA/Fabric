internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The checks that open secrets with a key the user entered (EI 1.24, 1.25, 1.27): `adoptIdentity`'s
/// adoption of the published identity and the backup key, `adoptBackupKey`'s adoption of the backup key alone, and
/// `enableBackup`'s key for a version another device created.
///
/// A secret is kept only when it derives the published key of its role (a cross-signing seed its Ed25519 key,
/// the backup key the version's Curve25519 public key), so a stale copy under the entered key is never
/// adopted (C70). Kept keys are stored with source `secretStorage`.
struct OperationUnlock {
    /// The kind's context.
    let context: IdentityOperationContext

    /// `adoptIdentity`: the documents of `SecretName.held` in order and the backup version read with them, then the own
    /// keys. The version read decides the backup in this transaction (EI 1.27), never a store that has not read one.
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
        switch Self.versionRead(in: results) {
        case .some(.version(let current)):
            if try adoptBackup(current, results, under: target, key: key, in: &txn), adopted[.master] != nil {
                next.facts.backup.signTarget = current.version
            }
        case .some(.none):
            try BackupStateStore.recordRead(.confirmedAbsent, trust: .notApplicable, in: &txn)
        case nil:
            if case .known(let version) = try BackupVersionReading.current(in: txn),
                try adoptBackupKey(results, under: target, key: key, publicKey: version.authData.publicKey, in: &txn)
            {
                try context.backupJobs.startRestore(of: version.version, in: &txn)
                if adopted[.master] != nil {
                    next.facts.backup.signTarget = version.version
                }
            }
        }
        Log.identity.info("identity adopted from secret storage: \(adopted.count, privacy: .public) keys")
        return try flow.advance(next, in: &txn)
    }

    /// The version `adoptIdentity` read with the secrets (EI 1.27: the unlock never decides from a cached `notRead`);
    /// absent in a payload a build before that read persisted, which falls back to the stored version.
    private static func versionRead(in results: [CheckResult]) -> VersionRead? {
        let offset = SecretName.held.count
        guard results.indices.contains(offset), case .version(let read) = results[offset] else {
            return nil
        }
        return read
    }

    /// Records the version `adoptIdentity` read in the same transaction as the identity: when the backup key in secret
    /// storage under the entered key derives its public key, the key is held, the version is adopted as the one uploads go
    /// to (`keyMatchesTrustedKey`) and its restore starts, so a new login restores history without waiting for another
    /// read; otherwise the read is recorded with the trust evaluated now (the identity just adopted may sign it).
    /// Returns whether the key was adopted.
    private func adoptBackup(
        _ current: ServerBackupVersion, _ results: [CheckResult], under target: SecretStorageKeyId, key: SecretStorageKey,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Bool {
        guard let version = try? BackupVersion(current.version.rawValue) else {
            Log.backup.error("the backup version read with the secrets does not decode; recorded as absent")
            try BackupStateStore.recordRead(.confirmedAbsent, trust: .notApplicable, in: &txn)
            return false
        }
        guard let known = try? KnownBackupVersion(version: version, rawAuthData: JSONValue.object(current.authData).encoded()) else {
            Log.backup.error("the backup version read with the secrets has auth data that does not decode; recorded as unusable")
            try BackupStateStore.recordRead(.unusable(version), trust: .notApplicable, in: &txn)
            return false
        }
        if current.algorithm == BackupTrustEvaluation.algorithm,
            try adoptBackupKey(results, under: target, key: key, publicKey: known.authData.publicKey, in: &txn)
        {
            try context.backupJobs.adopt(AdoptedBackupVersion(version: current.version, authData: current.authData), in: &txn)
            try context.backupJobs.startRestore(of: current.version, in: &txn)
            Log.backup.info("backup key adopted from secret storage for version \(current.version.rawValue, privacy: .public)")
            return true
        }
        let trust = try BackupTrustEvaluation.evaluate(known, algorithm: current.algorithm, own: context.device, in: txn)
        try BackupStateStore.recordRead(.known(known), trust: trust.code, in: &txn)
        return false
    }

    /// `adoptBackupKey`: the backup key in `m.megolm_backup.v1` under the entered key, read with the current version. It is
    /// kept only when it derives that version's public key: held (source `secretStorage`), the version adopted as the one
    /// uploads go to and its restore started, and the version signed with the master key afterwards when this device holds
    /// the published identity (EI 1.27 trust by key match). No cross-signing secret is read: the older recovery key this
    /// repair takes (EI 1.26 `secretEncryptedWithNonDefaultKey(m.megolm_backup.v1, O)`) opens only the copies a reset or a
    /// recovery-key change left under it, never the current identity's. A key that opens no current version, or no
    /// version at all, ends `secretsDoNotMatchIdentity` with nothing stored.
    func backupKey(_ copy: DocumentCopy, _ read: VersionRead, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard let target = payload.facts.target, case .secretStorageKey(let key) = try IdentityJournal.material(of: payload.operation, in: txn) else {
            return .failed(.localFault)
        }
        guard case .version(let current) = read, current.algorithm == BackupTrustEvaluation.algorithm, let published = current.publicKey,
            case .some(.copy(let entry)) = SecretEntries(content: copy.object).entries[target],
            let material = try? SecretStorageCrypto.decrypt(entry, as: .megolmBackupV1, key: key),
            let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, derived.base64 == published
        else {
            Log.backup.notice("the entered key opens no backup key that opens the current version")
            return try flow.end(payload, .secretsDoNotMatchIdentity, in: &txn)
        }
        try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: derived.bytes, source: .secretStorage, in: &txn)
        try context.backupJobs.adopt(AdoptedBackupVersion(version: current.version, authData: current.authData), in: &txn)
        try context.backupJobs.startRestore(of: current.version, in: &txn)
        Log.backup.info("backup key adopted from secret storage for version \(current.version.rawValue, privacy: .public)")
        var next = payload
        if try OperationPreparation.holdsPublishedCrossSigning(context.device, in: txn) {
            next.facts.backup.signTarget = current.version
        }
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
    ///
    /// Started without the default key, step 8 stored no key and removed every copy it found: still current with no
    /// copy left, it is on (the verdict then offers to store the key, EI 1.26 `backupKeyMissingFromSecretStorage`). A
    /// copy written since (a late loser's key, which opens no current version) is removed again, in the same rounds.
    /// The default key is read with them: one another device changed since step 1 means the key went under the old
    /// default, which a new device entering the new recovery key never opens; the operation ends
    /// `concurrentRecoveryKeyChange` and the configuration verdict asks for the repair (the audit's S-4).
    func backupKeyStored(
        _ read: VersionRead, _ copy: DocumentCopy, defaultKey: DocumentCopy, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        let flow = OperationFlow(context: context)
        guard case .some(.ours(let created)) = payload.facts.backup.winner, let ours = payload.facts.backup.publicKey,
            case .backup(_, let access) = try IdentityJournal.material(of: payload.operation, in: txn)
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
        if let target = payload.facts.target, DefaultKeyRead(content: defaultKey.object) != .key(target) {
            Log.backup.notice("the default secret-storage key changed while backup was turned on; the key went under the old one")
            return try flow.end(payload, .concurrentRecoveryKeyChange, in: &txn)
        }
        let entries = SecretEntries(content: copy.object)
        var next = payload
        switch (payload.facts.target, access) {
        case (.some(let target), .key(let key)):
            if case .some(.copy(let entry)) = entries.entries[target],
                let material = try? SecretStorageCrypto.decrypt(entry, as: .megolmBackupV1, key: key),
                let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, derived.base64 == ours
            {
                return try flow.advance(payload, in: &txn)
            }
            Log.backup.notice("the backup key in secret storage was overwritten after ours; storing it again")
        case (.none, _):
            guard !entries.entries.isEmpty else {
                return try flow.advance(payload, in: &txn)
            }
            Log.backup.notice("a backup key that opens no version was stored after our removal; removing it again")
            next = payload.updatingFacts { $0.staleSets[.megolmBackupV1] = entries.keyIds }
        case (.some, .notEntered):
            return .failed(.localFault)
        }
        let rounds = payload.facts.overwriteRounds + 1
        guard rounds < PatchSteps.roundLimit, let index = OperationFlow.phaseIndex(.patches(.storeBackupKey, resume: .refetch, onPrecondition: .fault), in: payload.kind)
        else {
            return try flow.end(payload, .concurrentEditing, in: &txn)
        }
        return try flow.jump(to: index, next.updatingFacts { $0.overwriteRounds = rounds }, in: &txn)
    }

    /// Stores the backup key under `target` when it derives `publicKey` (a version's `auth_data.public_key`); returns
    /// whether it did.
    private func adoptBackupKey(
        _ results: [CheckResult], under target: SecretStorageKeyId, key: SecretStorageKey, publicKey: String, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Bool {
        guard let entry = entry(results, secret: .megolmBackupV1, under: target),
            let material = try? SecretStorageCrypto.decrypt(entry, as: .megolmBackupV1, key: key),
            let derived = try? Curve25519PrivateKey(secret: material.secret).publicKey, derived.base64 == publicKey
        else {
            return false
        }
        try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: derived.bytes, source: .secretStorage, in: &txn)
        return true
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
