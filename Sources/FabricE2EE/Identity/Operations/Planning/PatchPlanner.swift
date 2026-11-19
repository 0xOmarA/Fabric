internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Plans the secret-storage patches of a patch phase from the operation's frozen facts and sealed material
/// (EI 1.25, 1.27, 1.28), when the phase is entered; the planned patches, ciphertexts included, are frozen in
/// the payload, so every retry writes the same entries.
///
/// The rules that make concurrent resets safe live here: the new keys are added only under N, never under O or
/// any other key ID; removals name exactly the key IDs frozen at the check before them; the backup key is
/// added under the new default in the same patch that removes its frozen stale set, and only when it opens the
/// version the operation's check read; when that check read no version, every copy it found is removed (EI 1.26:
/// the key in `m.megolm_backup.v1` always opens a version that holds every key, and no copy that opens none stays).
///
/// Every patch of `m.megolm_backup.v1` planned after that check (`carryDecision`) expects the document's entries as the
/// check read them (`facts.backupSeen`), its own earlier copies under the target besides: another device that reset the
/// backup and wrote its key since, under any key ID, fails the patch's precondition, and the operation reads and decides
/// again instead of writing a key that opens no current version over that key, or removing it (the audit's S-3). A
/// second decision that no longer carries the key removes the copy this operation wrote under the target, which would
/// open no current version. What is left uncovered is the moment between a patch's own read and its write: account data
/// has no compare-and-set on the server.
enum PatchPlanner {
    /// The patches of `group` for `payload`; an empty list skips the phase.
    static func plan(
        _ group: PatchGroup, for payload: IdentityOperationPayload, material: OperationMaterial, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> PlanResult {
        switch try unguarded(group, for: payload, material: material, in: txn) {
        case .fault: .fault
        case .patches(let patches): .patches(patches.map { guarded($0, for: payload) })
        }
    }

    /// The patches of `group` before the backup key's expectations.
    private static func unguarded(
        _ group: PatchGroup, for payload: IdentityOperationPayload, material: OperationMaterial, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> PlanResult {
        let facts = payload.facts
        switch group {
        case .describeNewKey:
            guard let newKey = facts.newKey else {
                return .fault
            }
            return .patches([.describeKey(newKey.id, newKey.description)])
        case .addCrossSigning:
            guard case .reset(let seeds, let key) = material, let target = facts.target else {
                return .fault
            }
            return encrypting(CrossSigningRole.allCases.map { HeldSecret(name: $0.secretName, material: seeds.seed($0)) }, under: target, key: key)
        case .addHeldSecrets:
            guard case .secretStorageKey(let key) = material, let target = facts.target,
                case .patches(let added) = encrypting(try heldSecrets(for: payload, in: txn), under: target, key: key),
                case .patches(let removed) = backupCopiesWithoutVersion(for: payload)
            else {
                return .fault
            }
            return .patches(added + removed + ownStaleCopy(for: payload, besides: removed))
        case .switchDefault:
            return switchPatch(for: payload)
        case .removeStaleCrossSigning:
            return removals(of: SecretName.crossSigning, stale: facts.staleSets)
        case .carryBackupKey:
            return carryPatch(for: payload, material: material, in: txn)
        case .removeOldCopies:
            guard case .key(let old) = facts.seenDefault, let target = facts.target, old != target else {
                return .patches([])
            }
            // Step 3's patches all landed: the compare-and-set switch runs only after its phase confirmed every one.
            let added = facts.planned.compactMap { patch -> SecretName? in
                guard case .secret(let name, let change) = patch, change.addition?.keyId == target else {
                    return nil
                }
                return name
            }
            // The backup key's old copy goes only while the latest decision still carries the key: one that no longer
            // does (another device reset the backup) leaves it, as it may be the only copy of the current version's key.
            var carried = false
            if case .some(.carry) = facts.backup.carry {
                carried = true
            }
            let names = Set(added).filter { $0 != .megolmBackupV1 || carried }
            return removals(of: SecretName.held.filter { names.contains($0) }, stale: Dictionary(uniqueKeysWithValues: names.map { ($0, [old]) }))
        case .removeOtherCopies:
            guard case .removeOtherCopies(let secret, let ids) = payload.kind, let change = try? SecretEntryChange(addition: nil, removals: Set(ids))
            else {
                return .fault
            }
            return .patches([.secret(secret, change)])
        case .storeBackupKey:
            return storeBackupPatch(for: payload, material: material)
        case .enableBackupPreference:
            return .patches([.keyBackup(.enabled)])
        case .disableBackupPreference:
            return .patches([.keyBackup(.disabled)])
        }
    }

    /// The default switch to N: unconditional in a reset (EI 1.28 step 9), compare-and-set from no default in
    /// `setupRecovery` and from O in `changeRecoveryKey`.
    private static func switchPatch(for payload: IdentityOperationPayload) -> PlanResult {
        guard let target = payload.facts.target, let seen = payload.facts.seenDefault else {
            return .fault
        }
        switch payload.kind {
        case .resetIdentity: return .patches([.defaultKey(.unconditional(to: target))])
        case .setupRecovery: return .patches([.defaultKey(.compareAndSet(expected: .none, to: target))])
        case .changeRecoveryKey: return .patches([.defaultKey(.compareAndSet(expected: seen, to: target))])
        case .bootstrapCrossSigning, .adoptIdentity, .adoptBackupKey, .enableBackup, .disableBackup, .resetBackup, .removeOtherCopies: return .fault
        }
    }

    /// EI 1.28 step 12: (a) the held backup key under N and the frozen stale set removed, in one patch; (b) with no
    /// version, every copy the step's check found removed (`backupCopiesWithoutVersion`); (c) nothing.
    private static func carryPatch(
        for payload: IdentityOperationPayload, material: OperationMaterial, in txn: borrowing WriteTransaction
    ) -> PlanResult {
        switch payload.facts.backup.carry {
        case .some(.carry):
            break
        case .some(.noVersion):
            return backupCopiesWithoutVersion(for: payload)
        case .some(.keyNotHeld), .none:
            return .patches([])
        }
        guard case .reset(_, let key) = material, let target = payload.facts.target,
            case .found(let held) = try? PrivateKeyStore.key(.backupDecryption, in: txn),
            let copy = try? SecretStorageCrypto.encrypt(held.material, as: .megolmBackupV1, under: target, key: key),
            let change = try? SecretEntryChange(addition: copy, removals: Set(payload.facts.staleSets[.megolmBackupV1] ?? []))
        else {
            return .fault
        }
        return .patches([.secret(.megolmBackupV1, change)])
    }

    /// The new backup key under the default, minus the frozen stale set (`enableBackup`, `resetBackup` step 4);
    /// nothing when a concurrent version won. Without the default key nothing is added: only the frozen stale set is
    /// removed, which both operations then freeze as every copy they found (`enableBackup`: none of them opens a version;
    /// `resetBackup`: none opens the new one, whose key only this device holds). No copy that opens no current version
    /// stays, so the configuration verdict asks for the recovery key (`backupKeyMissingFromSecretStorage`) instead of
    /// reading `consistent`.
    private static func storeBackupPatch(for payload: IdentityOperationPayload, material: OperationMaterial) -> PlanResult {
        if case .some(.theirs) = payload.facts.backup.winner {
            return .patches([])
        }
        if case .some(.existing) = payload.facts.backup.winner {
            return .patches([])
        }
        guard case .backup(let backupKey, .key(let key)) = material, let target = payload.facts.target else {
            return removals(of: [.megolmBackupV1], stale: payload.facts.staleSets)
        }
        guard let copy = try? SecretStorageCrypto.encrypt(backupKey, as: .megolmBackupV1, under: target, key: key),
            let change = try? SecretEntryChange(addition: copy, removals: Set(payload.facts.staleSets[.megolmBackupV1] ?? []))
        else {
            return .fault
        }
        return .patches([.secret(.megolmBackupV1, change)])
    }

    /// With no backup version (`carryDecision` read none), `removeEncryption` of every key ID in `m.megolm_backup.v1` that
    /// check froze: no copy there opens a version (a client that deletes backups without clearing secret storage leaves
    /// one). Left in place, a copy under O (`changeRecoveryKey` removes O's entries only from the secrets it added) or
    /// under any other key ID than the default would be a backup key that opens nothing, reported as
    /// `secretEncryptedWithNonDefaultKey` with a repair that cannot succeed, since adopting it needs a version. Nothing
    /// otherwise.
    private static func backupCopiesWithoutVersion(for payload: IdentityOperationPayload) -> PlanResult {
        guard case .some(.noVersion) = payload.facts.backup.carry else {
            return .patches([])
        }
        return removals(of: [.megolmBackupV1], stale: payload.facts.staleSets)
    }

    /// After a second `carryDecision` that no longer carries the backup key, the removal of the copy this operation wrote
    /// under the target in an earlier round, which opens no current version: only when the second check read one of
    /// this operation's own copies there (a round whose write never landed finds another device's key, which stays), and
    /// not when `removed` already removes the target's entry. The removal expects that copy and nothing else.
    private static func ownStaleCopy(for payload: IdentityOperationPayload, besides removed: [SecretStoragePatch]) -> [SecretStoragePatch] {
        guard let target = payload.facts.target, case .some(.object(let read)) = payload.facts.backupSeen?[target] else {
            return []
        }
        let own = ownCopies(under: target, in: payload.facts)
        guard own.contains(where: { sameEntry($0, read) }) else {
            return []
        }
        if case .some(.carry) = payload.facts.backup.carry {
            return []
        }
        let removesTarget = removed.contains { patch in
            guard case .secret(.megolmBackupV1, let change) = patch else {
                return false
            }
            return change.removals.contains(target)
        }
        guard !removesTarget, let change = try? SecretEntryChange(addition: nil, removals: [target]) else {
            return []
        }
        return [.secret(.megolmBackupV1, change.expecting([SecretEntryExpectation(keyId: target, acceptable: own.map { .object($0) })]))]
    }

    /// The patch with the backup key's expectations: a `m.megolm_backup.v1` patch planned after `carryDecision` writes only
    /// while every entry that check read, and every key ID it touches, holds what the check read or what this operation's
    /// own planned patches leave there. Any other patch, every patch before the check, and one planned with its own
    /// expectations (`ownStaleCopy`) are unchanged.
    private static func guarded(_ patch: SecretStoragePatch, for payload: IdentityOperationPayload) -> SecretStoragePatch {
        guard case .secret(.megolmBackupV1, let change) = patch, change.expected.isEmpty, let seen = payload.facts.backupSeen else {
            return patch
        }
        var ids = Set(seen.keys).union(change.removals)
        if let added = change.addition?.keyId {
            ids.insert(added)
        }
        // Under each key ID: what the check read, or what this operation's own planned patches leave there (no entry where
        // one removes it, a copy one adds). Only another device's write differs from all of them; this operation's own
        // earlier phases never fail its later patches.
        let expectations = ids.map { id -> SecretEntryExpectation in
            var acceptable: [JSONValue?] = [seen[id]]
            if ownRemovals(of: id, in: payload.facts) {
                acceptable.append(Optional<JSONValue>.none)
            }
            acceptable += ownCopies(under: id, in: payload.facts).map { .object($0) }
            return SecretEntryExpectation(keyId: id, acceptable: acceptable)
        }
        return .secret(.megolmBackupV1, change.expecting(expectations))
    }

    /// Whether two entries hold the same members, whatever their order (a server may store account data re-serialised).
    private static func sameEntry(_ left: JSONObject, _ right: JSONObject) -> Bool {
        let members = { (object: JSONObject) in Dictionary(object.members.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last }) }
        return members(left) == members(right)
    }

    /// Whether a backup-key patch this operation planned removes the entry under `id`.
    private static func ownRemovals(of id: SecretStorageKeyId, in facts: OperationFacts) -> Bool {
        facts.planned.contains { patch in
            guard case .secret(.megolmBackupV1, let change) = patch else {
                return false
            }
            return change.removals.contains(id)
        }
    }

    /// The backup-key copies this operation planned under `id`, in planning order.
    private static func ownCopies(under id: SecretStorageKeyId, in facts: OperationFacts) -> [JSONObject] {
        facts.planned.compactMap { patch in
            guard case .secret(.megolmBackupV1, let change) = patch, let addition = change.addition, addition.keyId == id else {
                return nil
            }
            return addition.encrypted
        }
    }

    /// `removeEncryption(stale[name])` for each of `names` with a non-empty stale set.
    private static func removals(of names: [SecretName], stale: [SecretName: [SecretStorageKeyId]]) -> PlanResult {
        .patches(
            names.compactMap { name in
                guard let ids = stale[name], let change = try? SecretEntryChange(addition: nil, removals: Set(ids)) else {
                    return nil
                }
                return .secret(name, change)
            })
    }

    /// `addEncryption(target)` of each secret.
    private static func encrypting(_ secrets: [HeldSecret], under target: SecretStorageKeyId, key: SecretStorageKey) -> PlanResult {
        var patches: [SecretStoragePatch] = []
        for secret in secrets {
            guard let copy = try? SecretStorageCrypto.encrypt(secret.material, as: secret.name, under: target, key: key) else {
                return .fault
            }
            patches.append(.secret(secret.name, .adding(copy)))
        }
        return .patches(patches)
    }

    /// The private keys this device holds, as the secrets they are stored as. The backup key is among them only when it
    /// derives the public key of the version the operation's check read (`carryDecision`): a held key that stopped
    /// opening the current version (another device reset the backup) would otherwise replace or stand beside the copy
    /// that opens it, and `changeRecoveryKey` would then remove that copy with the old key's entries. With a version it
    /// does not open, `m.megolm_backup.v1` is left as it is; with no version, its copies are removed instead
    /// (`backupCopiesWithoutVersion`).
    private static func heldSecrets(for payload: IdentityOperationPayload, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [HeldSecret]
    {
        var usages: [PrivateKeyUsage] = [.master, .selfSigning, .userSigning]
        if case .some(.carry) = payload.facts.backup.carry {
            usages.append(.backupDecryption)
        }
        var held: [HeldSecret] = []
        for usage in usages {
            if case .found(let key) = try PrivateKeyStore.key(usage, in: txn) {
                held.append(HeldSecret(name: usage.secretName, material: key.material))
            }
        }
        return held
    }
}

/// One private key with the secret name it is stored under. Unloggable: it holds the key.
struct HeldSecret: Sendable, CustomReflectable {
    /// The secret's name.
    let name: SecretName
    /// The private key.
    let material: PrivateKeyMaterial

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// What planning a patch phase produced.
enum PlanResult: Sendable {
    /// These patches, in order (none skips the phase).
    case patches([SecretStoragePatch])
    /// A fact or material the phase needs is missing: a Fabric bug.
    case fault
}
