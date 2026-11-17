internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The reads and decisions of the check phases (EI 1.28 steps 1, 3, 5, 8, 10, 12; EI 1.27's version reads):
/// every precondition of an identity operation is decided here, in the recording transaction of the check's
/// last read, from latest server copies only.
struct OperationChecks {
    /// The kind's context.
    let context: IdentityOperationContext

    /// The reads of `kind`, in order; the own-keys read, when there is one, is always last, so its full answer
    /// is at hand when the check decides.
    static func reads(of kind: CheckKind) -> [CheckRead] {
        switch kind {
        case .seenDefault: [.document(.defaultKey)]
        case .publication, .masterStillOurs: [.ownKeys]
        case .switchConfirmed: [.document(.defaultKey)] + SecretName.held.map { .document(.secret($0)) } + [.ownKeys]
        case .backupBefore, .backupAfterCreate, .replacedKeysHeld: [.version]
        case .carryDecision: [.document(.secret(.megolmBackupV1)), .version, .document(.defaultKey)]
        case .unlockSecrets: SecretName.held.map { .document(.secret($0)) } + [.version, .ownKeys]
        case .unlockBackupKey: [.document(.secret(.megolmBackupV1)), .version]
        case .winnerKey: [.document(.secret(.megolmBackupV1))]
        case .stillWinning: [.version]
        case .backupKeyStored: [.version, .document(.secret(.megolmBackupV1)), .document(.defaultKey)]
        case .backupCopiesWithoutKey: [.document(.secret(.megolmBackupV1))]
        case .backupKeyStaleSet: [.document(.defaultKey), .document(.secret(.megolmBackupV1)), .version]
        }
    }

    /// Whether the check has nothing to read for `payload` and is skipped: `enableBackup` that found a version before
    /// it created one created nothing, so its read-back after the create has nothing to compare (EI 1.27: it adopts
    /// that version, whose key step 6 reads); and the read of the copies `enableBackup` removes runs only when the user
    /// started it without the default key (with the key, step 8 writes the new key under it instead).
    static func isSkipped(_ kind: CheckKind, for payload: IdentityOperationPayload) -> Bool {
        switch kind {
        case .winnerKey:
            if case .some(.ours) = payload.facts.backup.winner {
                return true
            }
            return false
        case .replacedKeysHeld:
            if case .some(.version) = payload.facts.backup.before {
                return false
            }
            return true
        case .backupAfterCreate:
            if case .some(.existing) = payload.facts.backup.winner {
                return true
            }
            return false
        case .stillWinning:
            if case .some(.ours) = payload.facts.backup.winner {
                return false
            }
            return true
        case .backupKeyStored:
            if case .some(.ours) = payload.facts.backup.winner {
                return false
            }
            return true
        case .backupCopiesWithoutKey:
            if case .some(.ours) = payload.facts.backup.winner, payload.facts.target == nil {
                return false
            }
            return true
        case .seenDefault, .publication, .masterStillOurs, .switchConfirmed, .carryDecision, .unlockSecrets, .unlockBackupKey, .backupBefore,
            .backupKeyStaleSet:
            return false
        }
    }

    /// The decision after the last read; `keys` is the own-keys answer when the check reads one.
    func decide(
        _ kind: CheckKind, results: [CheckResult], keys: DeviceKeysQueryResult?, _ payload: IdentityOperationPayload,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        let flow = OperationFlow(context: context)
        switch kind {
        case .seenDefault:
            return try seenDefault(document(results, 0), payload, in: &txn)
        case .publication:
            return try publication(keys, payload, in: &txn)
        case .masterStillOurs:
            return try stillOurs(keys, payload, in: &txn) { next, txn throws(StoreFailure) in try flow.advance(next, in: &txn) }
        case .switchConfirmed(let retryFrom):
            return try switchConfirmed(results, keys: keys, retryFrom: retryFrom, payload, in: &txn)
        case .carryDecision:
            // The repair writes under the default the user entered: one another device changed since step 1 would get the
            // held secrets under the old key (the audit's S-4). The default is read last, so a check in flight from a
            // build before that read reads it on resuming.
            if case .changeRecoveryKey(.currentDefault) = payload.kind, let target = payload.facts.target,
                DefaultKeyRead(content: content(document(results, 2))) != .key(target)
            {
                Log.identity.notice("the default secret-storage key changed since the repair began; nothing is written")
                return try flow.end(payload, .concurrentRecoveryKeyChange, in: &txn)
            }
            let backup = content(document(results, 0))
            return try carryDecision(
                SecretEntries(content: backup).keyIds, seen: Self.entries(of: backup), version(results, 1), payload, in: &txn)
        case .unlockSecrets:
            return try OperationUnlock(context: context).decide(results, keys: keys, payload, in: &txn)
        case .unlockBackupKey:
            return try OperationUnlock(context: context).backupKey(document(results, 0), version(results, 1), payload, in: &txn)
        case .backupBefore:
            let before = version(results, 0)
            let next = payload.updatingFacts { facts in
                facts.backup.before = before
                if case .enableBackup = payload.kind, case .version(let existing) = before {
                    facts.backup.winner = .existing(existing)
                }
            }
            return try flow.advance(next, in: &txn)
        case .backupAfterCreate:
            return try backupAfterCreate(version(results, 0), payload, in: &txn)
        case .winnerKey:
            return try OperationUnlock(context: context).winnerKey(document(results, 0), payload, in: &txn)
        case .stillWinning:
            return try stillWinning(version(results, 0), payload, in: &txn)
        case .backupKeyStored:
            return try OperationUnlock(context: context).backupKeyStored(
                version(results, 0), document(results, 1), defaultKey: document(results, 2), payload, in: &txn)
        case .backupCopiesWithoutKey:
            let copies = SecretEntries(content: content(document(results, 0))).keyIds
            if !copies.isEmpty {
                Log.backup.notice("secret storage holds backup keys that open no version; they are removed (\(copies.count, privacy: .public))")
            }
            return try flow.advance(payload.updatingFacts { $0.staleSets[.megolmBackupV1] = copies }, in: &txn)
        case .backupKeyStaleSet:
            guard case .some(.ours(let adopted)) = payload.facts.backup.winner else {
                return .failed(.localFault)
            }
            guard try Self.isStillCurrent(adopted, read: version(results, 2), in: txn) else {
                Log.backup.notice("the backup version the reset made is no longer current; its key is not stored and the old version stays")
                return try flow.end(payload, .backupVersionChanged, in: &txn)
            }
            let copies = SecretEntries(content: content(document(results, 1))).keyIds
            guard let target = payload.facts.target else {
                if !copies.isEmpty {
                    Log.backup.notice("backup reset without the default key removes the replaced backup keys (\(copies.count, privacy: .public))")
                }
                return try flow.advance(payload.updatingFacts { $0.staleSets[.megolmBackupV1] = copies }, in: &txn)
            }
            guard DefaultKeyRead(content: content(document(results, 0))) == .key(target) else {
                return try flow.end(payload, .concurrentRecoveryKeyChange, in: &txn)
            }
            let stale = copies.filter { $0 != target }
            return try flow.advance(payload.updatingFacts { $0.staleSets[.megolmBackupV1] = stale }, in: &txn)
        case .replacedKeysHeld:
            return try replacedKeysHeld(version(results, 0), payload, in: &txn)
        }
    }

    /// `resetBackup` step 9 (EI 1.27): before the key step writes the new key over the old one and step 11 deletes the old
    /// version, the version the reset made and uploaded to is still the server's current one (read last, after the
    /// documents) and the one the store knows as current. Another device that replaced it after the upload drain (or
    /// during it, before any version read recorded that, as when no session waited) leaves its own version current; a
    /// reset that went on would write a key that opens no current version over that device's key and delete the old
    /// version, so it ends `backupVersionChanged` with nothing written. A resume of the key step comes back here and
    /// reads the version again.
    private static func isStillCurrent(_ adopted: BackupVersionID, read: VersionRead, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard case .version(let current) = read, current.version == adopted else {
            return false
        }
        return try BackupProgressRows.isCurrent(adopted, in: txn)
    }

    /// The count of held sessions known to be in the version `resetBackup` replaces, frozen as the keys-held check
    /// is entered (before its read).
    static func enteringReplacedKeysHeld(_ payload: IdentityOperationPayload, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> IdentityOperationPayload
    {
        guard case .some(.version(let old)) = payload.facts.backup.before else {
            return payload
        }
        let held = try BackupProgressRows.sessionsHeld(in: old.version, in: txn)
        return payload.updatingFacts { $0.backup.heldInReplaced = held }
    }

    /// EI 1.27 step 1 (C73): replacing V loses nothing only if this device holds every key the server holds in V;
    /// `.acceptedLoss` also goes on while the server holds no more keys than the consent named. Otherwise the
    /// operation ends `consentRequired` with the server's count, before anything is created.
    private func replacedKeysHeld(_ read: VersionRead, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard case .resetBackup(let consent) = payload.kind, case .some(.version(let old)) = payload.facts.backup.before,
            let held = payload.facts.backup.heldInReplaced
        else {
            return .failed(.localFault)
        }
        guard case .version(let current) = read, current.version == old.version else {
            Log.backup.notice("the backup version to replace changed before the reset created its own")
            return try flow.end(payload, .backupVersionChanged, in: &txn)
        }
        guard current.count > held else {
            return try flow.advance(payload, in: &txn)
        }
        switch consent {
        case .acceptedLoss(let accepted) where current.count <= accepted:
            Log.backup.notice("backup reset replaces a version holding keys this device lacks, with the user's consent")
            return try flow.advance(payload, in: &txn)
        case .acceptedLoss, .restoreFirst:
            return try flow.askConsent(payload, keysAtRisk: current.count, in: &txn)
        }
    }

    /// EI 1.28 step 1's O, and the preconditions some operations put on it.
    private func seenDefault(_ copy: DocumentCopy, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        let seen: DefaultKeyName =
            switch DefaultKeyRead(content: content(copy)) {
            case .key(let id): .key(id)
            case .none, .undecodable: .none
            }
        switch (payload.kind, seen) {
        case (.setupRecovery, .key):
            return try flow.end(payload, .recoveryCreatedElsewhere, in: &txn)
        case (.changeRecoveryKey(.currentDefault), _), (.enableBackup, _), (.resetBackup, _):
            if let target = payload.facts.target, seen != .key(target) {
                return try flow.end(payload, .concurrentRecoveryKeyChange, in: &txn)
            }
        case (.setupRecovery, .none), (.changeRecoveryKey(.newKey), _), (.resetIdentity, _), (.bootstrapCrossSigning, _), (.adoptIdentity, _),
            (.adoptBackupKey, _), (.removeOtherCopies, _), (.disableBackup, _):
            break
        }
        return try flow.advance(payload.updatingFacts { $0.seenDefault = seen }, in: &txn)
    }

    /// EI 1.28 step 3: the published master is the generated one; the new keys become this device's (stored with
    /// their public halves, the own identity pinned as verified), so the verdict and trust follow at once. A read that
    /// shows another master is weighed by `weigh` (B-6, C67): the upload was accepted, so the generated keys are never
    /// dropped on one read. When the reads run out, the operation ends `publicationUnconfirmed` and the generated
    /// private keys go to the private-key store, so the identity the server accepted can still be used once it shows it.
    private func publication(_ keys: DeviceKeysQueryResult?, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        let flow = OperationFlow(context: context)
        guard let identity = payload.facts.identity, let keys else {
            return .failed(.localFault)
        }
        let seeds: CrossSigningSeeds
        switch try IdentityJournal.material(of: payload.operation, in: txn) {
        case .crossSigning(let generated), .reset(let generated, _): seeds = generated
        case .empty, .secretStorageKey, .backup: return .failed(.localFault)
        }
        var before = payload.facts.masterBefore
        if before == nil {
            before = try storedMaster(in: txn)
        }
        let noted = payload.updatingFacts { $0.masterBefore = before }
        switch Self.weigh(publishedMaster(in: keys), ours: identity.master, earlier: before, reads: payload.facts.publication) {
        case .ours:
            break
        case .another:
            Log.identity.notice("two reads after our upload show another identity; it stands")
            return try flow.end(noted, .resetSuperseded, in: &txn)
        case .exhausted:
            Log.identity.notice("the server kept showing another identity after our upload; the generated keys are kept")
            guard try hold(seeds, in: &txn) else {
                return .failed(.localFault)
            }
            return try flow.end(noted, .publicationUnconfirmed, in: &txn)
        case .readAgain(let reads):
            Log.identity.info("a read after our upload does not show it yet; reading again (\(reads.looks, privacy: .public))")
            return .next(.drain, noted.updatingFacts { $0.publication = reads }.at(.waiting))
        }
        let own = context.device.user
        try CrossSigningKeys.store(
            ListedCrossSigningKeys(
                master: keys.masterKeys[own]?.validValue, selfSigning: keys.selfSigningKeys[own]?.validValue,
                userSigning: keys.userSigningKeys[own]?.validValue),
            of: own, nid: try txn.intern(own), in: &txn)
        guard try hold(seeds, in: &txn) else {
            return .failed(.localFault)
        }
        if let master = try? Ed25519PublicKey(base64: identity.master) {
            try IdentityPins.markVerified(own, master: master, in: &txn)
        }
        Log.identity.info("generated cross-signing identity confirmed published")
        return try flow.advance(noted.updatingFacts { $0.publication = PublicationReads() }, in: &txn)
    }

    /// What one read of the own keys after the identity upload shows (B-6, C67). The generated master: `ours`. The
    /// master from before the operation, or none: a read that has not caught up, read again. Any other valid master is
    /// taken for another device's upload only when two reads in a row show the same one (`another`): one read can come
    /// from a worker that still holds an upload ours replaced. `exhausted` after `PublicationReads.limit` reads.
    static func weigh(_ published: String?, ours: String, earlier: String?, reads: PublicationReads) -> PublishedMasterRead {
        if published == ours {
            return .ours
        }
        let another: String? = (published == nil || published == earlier) ? nil : published
        if let another, reads.another == another {
            return .another
        }
        let looks = reads.looks + 1
        guard looks < PublicationReads.limit else {
            return .exhausted
        }
        return .readAgain(PublicationReads(looks: looks, another: another))
    }

    /// EI 1.28 steps 5, 8 and 10: the published master is still ours. Step 3 confirmed it, so a read that shows the
    /// master from before the operation, or none, has not caught up: it is read again, and when the reads run out the
    /// operation goes on as step 3 found (`onOurs`). Another master on two reads in a row is another device's reset:
    /// compensation, then `concurrentReset`.
    private func stillOurs(
        _ keys: DeviceKeysQueryResult?, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction,
        onOurs: (IdentityOperationPayload, inout WriteTransaction) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        let flow = OperationFlow(context: context)
        guard let ours = payload.facts.identity?.master else {
            return .failed(.localFault)
        }
        switch Self.weigh(publishedMaster(in: keys), ours: ours, earlier: payload.facts.masterBefore, reads: payload.facts.publication) {
        case .ours:
            return try onOurs(payload.updatingFacts { $0.publication = PublicationReads() }, &txn)
        case .exhausted:
            Log.identity.notice("reads after step 3 kept showing an older identity; going on as step 3 confirmed ours")
            return try onOurs(payload.updatingFacts { $0.publication = PublicationReads() }, &txn)
        case .another:
            Log.identity.notice("identity operation found another identity published after ours")
            return try flow.compensate(payload, then: .concurrentReset, in: &txn)
        case .readAgain(let reads):
            Log.identity.info("a read after our upload shows an older identity; reading again (\(reads.looks, privacy: .public))")
            return .next(.drain, payload.updatingFacts { $0.publication = reads }.at(.waiting))
        }
    }

    /// Stores the generated private keys with their public halves; false when a seed derives no key.
    private func hold(_ seeds: CrossSigningSeeds, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        for role in CrossSigningRole.allCases {
            guard let publicKey = try? IdentitySigning.key(seeds.seed(role)).publicKey.bytes else {
                return false
            }
            try PrivateKeyStore.store(seeds.seed(role), as: role.privateKeyUsage, publicKey: publicKey, source: .generatedHere, in: &txn)
        }
        return true
    }

    /// The own master key this store held before the operation's reads, unpadded Base64.
    private func storedMaster(in txn: borrowing WriteTransaction) throws(StoreFailure) -> String? {
        guard case .interned(let nid) = try txn.lookup(context.device.user), case .found(let stored) = try CrossSigningKeys.key(.master, of: nid, in: txn)
        else {
            return nil
        }
        return Base64.encode(stored.publicKey)
    }

    /// EI 1.28 step 10: the master is still ours and the default is N; the stale sets are frozen from the copies
    /// read now. A stale default over ours goes back to step 8, at most five rounds.
    private func switchConfirmed(
        _ results: [CheckResult], keys: DeviceKeysQueryResult?, retryFrom: Int64, _ payload: IdentityOperationPayload,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        guard let target = payload.facts.target else {
            return .failed(.localFault)
        }
        return try stillOurs(keys, payload, in: &txn) { payload, txn throws(StoreFailure) in
            try defaultIsOurs(results, target: target, retryFrom: retryFrom, payload, in: &txn)
        }
    }

    /// Step 10 once the master is still ours: the default is N, and the stale sets are frozen from the copies read now.
    private func defaultIsOurs(
        _ results: [CheckResult], target: SecretStorageKeyId, retryFrom: Int64, _ payload: IdentityOperationPayload,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        let flow = OperationFlow(context: context)
        guard DefaultKeyRead(content: content(document(results, 0))) == .key(target) else {
            let rounds = payload.facts.switchRounds + 1
            guard rounds <= Self.switchRoundLimit, let index = OperationFlow.checkIndex(numbered: retryFrom, in: payload.kind) else {
                return try flow.end(payload, .concurrentEditing, in: &txn)
            }
            Log.identity.notice("a stale default key was written over ours; checking again")
            return try flow.jump(to: index, payload.updatingFacts { $0.switchRounds = rounds }, in: &txn)
        }
        var stale: [SecretName: [SecretStorageKeyId]] = [:]
        for (offset, secret) in SecretName.held.enumerated() {
            let others = SecretEntries(content: content(document(results, offset + 1))).keyIds.filter { $0 != target }
            if !others.isEmpty {
                stale[secret] = others
            }
        }
        return try flow.advance(payload.updatingFacts { $0.staleSets = stale }, in: &txn)
    }

    /// Whether the held backup key opens the current version. EI 1.28 step 12: (a) carry, (b) remove the copies, none of
    /// which opens a version, (c) leave `m.megolm_backup.v1` as it is. `setupRecovery` and `changeRecoveryKey` decide it
    /// before `addHeldSecrets`, which writes the backup key only in (a) and removes the copies in (b): a key that opens no
    /// current version never goes into secret storage, and none is left there (EI 1.26). `copies` are the key IDs in
    /// `m.megolm_backup.v1`, read before the version, so in (b) they are frozen as its stale set: each was there before a
    /// version read that found none, so none opens a version, and an entry under a key ID first written after the read
    /// (by a device that creates a version after it) is never removed. The entries read (`seen`) are frozen too: every
    /// backup-key patch planned after the check writes only over them, and one that finds another entry (another device
    /// reset the backup and wrote its key) brings the operation back here (the audit's S-3).
    private func carryDecision(
        _ copies: [SecretStorageKeyId], seen: [SecretStorageKeyId: JSONValue], _ read: VersionRead, _ payload: IdentityOperationPayload,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        let decision: CarryDecision
        switch read {
        case .none:
            decision = .noVersion
            if !copies.isEmpty {
                Log.backup.notice("no backup version: the backup keys in secret storage open nothing and are removed (\(copies.count, privacy: .public))")
            }
        case .version(let version):
            if case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: txn), let key = version.publicKey,
                let published = try? Curve25519PublicKey(base64: key), published.bytes == held.publicKey
            {
                decision = .carry(version.version)
            } else {
                Log.backup.notice("the backup key in secret storage stays as it is: no held key opens the current version")
                decision = .keyNotHeld
            }
        }
        let next = payload.updatingFacts { facts in
            facts.backup.carry = decision
            facts.backupSeen = seen
            if case .noVersion = decision {
                facts.staleSets[.megolmBackupV1] = copies
            }
            if case .carry(let version) = decision, case .resetIdentity = payload.kind {
                facts.backup.signTarget = version
            }
        }
        return try OperationFlow(context: context).advance(next, in: &txn)
    }

    /// EI 1.27: after the create, the current version is ours or a concurrent device's.
    private func backupAfterCreate(_ read: VersionRead, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard let created = payload.facts.backup.created else {
            return .failed(.localFault)
        }
        switch read {
        case .version(let current) where current.version == created:
            return try OperationFlow(context: context).advance(payload.updatingFacts { $0.backup.winner = .ours(created) }, in: &txn)
        case .version(let current):
            Log.backup.notice("a concurrent backup version won; ours is deleted")
            return try OperationFlow(context: context).advance(payload.updatingFacts { $0.backup.winner = .theirs(current) }, in: &txn)
        case .none:
            return try OperationFlow(context: context).end(payload, .backupVersionChanged, in: &txn)
        }
    }

    /// EI 1.27: before `enableBackup` adopts the version it created and won with, the version is read again. A device
    /// that read no version before ours existed may have created a later one, which is now current and wins; ours
    /// yields to it (`yieldLate`).
    private func stillWinning(_ read: VersionRead, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard case .some(.ours(let created)) = payload.facts.backup.winner else {
            return .failed(.localFault)
        }
        switch read {
        case .version(let current) where current.version == created:
            return try OperationFlow(context: context).advance(payload, in: &txn)
        case .version(let current):
            return try OperationFlow(context: context).yieldLate(to: current, payload, in: &txn)
        case .none:
            return try OperationFlow(context: context).end(payload, .backupVersionChanged, in: &txn)
        }
    }

    /// The master key `/keys/query` publishes for this account, unpadded Base64.
    func publishedMaster(in keys: DeviceKeysQueryResult?) -> String? {
        keys?.masterKeys[context.device.user]?.validValue?.keys.entries.first { $0.id.algorithm == .ed25519 }?.value
    }

    /// The document read at `index`, absent when the read is missing (a Fabric bug the decision treats as absent).
    private func document(_ results: [CheckResult], _ index: Int) -> DocumentCopy {
        guard results.indices.contains(index), case .document(let copy) = results[index] else {
            return .absent
        }
        return copy
    }

    /// The version read at `index`.
    private func version(_ results: [CheckResult], _ index: Int) -> VersionRead {
        guard results.indices.contains(index), case .version(let read) = results[index] else {
            return .none
        }
        return read
    }

    /// A copy's content, `nil` for an absent document.
    private func content(_ copy: DocumentCopy) -> JSONObject? {
        switch copy {
        case .absent: nil
        case .present(let object): object
        }
    }

    /// The entries of a secret document's `encrypted` map by key ID, as stored (an absent document or map has none).
    private static func entries(of content: JSONObject?) -> [SecretStorageKeyId: JSONValue] {
        guard case .some(.object(let map)) = content?["encrypted"] else {
            return [:]
        }
        var entries: [SecretStorageKeyId: JSONValue] = [:]
        for member in map.members {
            if let id = try? SecretStorageKeyId(member.key.rawValue) {
                entries[id] = member.value
            }
        }
        return entries
    }

    /// The step-10 rounds after which a reset stops (EI 1.28).
    static let switchRoundLimit: Int64 = 5
}

/// One read of a check.
enum CheckRead: Sendable, Equatable {
    /// `POST /keys/query` for the own keys.
    case ownKeys
    /// `GET` a secret-storage document.
    case document(SecretStorageDocument)
    /// `GET /room_keys/version`.
    case version

    /// The remote step that issues the read.
    var step: IdentityOperationStep {
        switch self {
        case .ownKeys: .query
        case .document: .fetch
        case .version: .backupRead
        }
    }
}
