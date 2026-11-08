import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The `CryptoState/` repositories' behaviour beyond the watermark (EI 1.5, 1.13, 1.19, 1.21): key-ID
/// counters, the pre-key lifecycle, retirement, inbound copy replacement and the stored private keys.
@Suite(.scratchDirectory)
struct CryptoRepositoryTests {
    /// Key IDs are drawn from a counter that never repeats; the boot-session jump moves it to the next
    /// multiple of 2^32, and IDs are the 11-character Base64 of the counter's eight big-endian bytes (V7).
    @Test func keyIdsNeverRepeatAndJumpToTheNextEpochAtABootChange() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let secrets = try OlmAccountSecrets.generate()
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmAccountStore.create(NewOlmAccount(secrets: secrets, deviceKeys: Array("{}".utf8)), in: &txn)
        }
        let three = try KeyIdCount(3)
        let two = try KeyIdCount(2)

        // Act
        let first = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmAccountStore.reserveKeyIds(three, in: &txn)
        }.value
        let jumped = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmAccountStore.jumpKeyCounterToNextEpoch(in: &txn)
        }.value
        let second = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmAccountStore.reserveKeyIds(two, in: &txn)
        }.value
        let account = try await CryptoStore.read(try bound.fixture.readers()) { snapshot throws(StoreFailure) in
            try OlmAccountStore.account(in: snapshot)
        }

        // Assert
        #expect(first.ids.map(\.counter.value) == [0, 1, 2])
        #expect(first.ids.map(\.text) == ["AAAAAAAAAAA", "AAAAAAAAAAE", "AAAAAAAAAAI"])
        #expect(jumped.value == 1 << 32)
        #expect(second.ids.map(\.counter.value) == [1 << 32, (1 << 32) + 1])
        #expect(try second.ids.map { try PreKeyId($0.text) } == second.ids)
        #expect(first.watermark.value == 1)
        #expect(second.watermark.value == 2)
        guard case .found(let stored) = account else {
            Issue.record("the account is missing")
            return
        }
        #expect(stored.nextKeyCounter.value == (1 << 32) + 2)
        #expect(stored.deviceKeysState == .unpublished)
        #expect(stored.secrets.identityKey.publicKey == secrets.identityKey.publicKey)
        #expect(stored.secrets.signingKey.seed.revealedForTest == secrets.signingKey.seed.revealedForTest)
    }

    /// A batch moves generated, uploading, published; publishing a batch with a newer fallback key
    /// supersedes the published fallback at the given server instant; a consumed key is gone.
    @Test func preKeyBatchesMoveThroughTheirStatesAndANewFallbackSupersedesTheOld() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let firstBatch = IntentID.random()
        let secondBatch = IntentID.random()
        let oneTime = try Curve25519PrivateKey.generate()
        let oldFallback = try Curve25519PrivateKey.generate()
        let newFallback = try Curve25519PrivateKey.generate()
        let published = ServerInstant(milliseconds: 1_700_000_123_000)
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try OlmAccountStore.create(
                NewOlmAccount(secrets: try lifted { () throws(KeyValidationError) in try OlmAccountSecrets.generate() }, deviceKeys: [1]),
                in: &txn)
        }

        // Act
        let generated = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            let ids = try OlmAccountStore.reserveKeyIds(try lifted { () throws(PreKeyIdError) in try KeyIdCount(2) }, in: &txn).ids
            _ = try PreKeyStore.insert(
                [
                    NewPreKey(id: ids[0], kind: .oneTime, privateKey: oneTime, signedJSON: [1]),
                    NewPreKey(id: ids[1], kind: .fallback, privateKey: oldFallback, signedJSON: [2]),
                ], batch: firstBatch, in: &txn)
            let afterInsert = try PreKeyStore.keys(.fallback, state: .generated, in: txn).map(\.phase)
            try PreKeyStore.markUploading(batch: firstBatch, in: &txn)
            let afterUpload = try PreKeyStore.keys(.fallback, state: .uploading, in: txn).map(\.phase)
            try PreKeyStore.markPublished(batch: firstBatch, now: published, in: &txn)
            return [afterInsert, afterUpload, try PreKeyStore.keys(.fallback, state: .published, in: txn).map(\.phase)]
        }.value
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            let ids = try OlmAccountStore.reserveKeyIds(try lifted { () throws(PreKeyIdError) in try KeyIdCount(1) }, in: &txn).ids
            _ = try PreKeyStore.insert(
                [NewPreKey(id: ids[0], kind: .fallback, privateKey: newFallback, signedJSON: [3])], batch: secondBatch, in: &txn)
            try PreKeyStore.markPublished(batch: secondBatch, now: published, in: &txn)
        }
        let consumed = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            guard case .found(let key) = try PreKeyStore.key(publicKey: oneTime.publicKey, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "one-time key missing"))
            }
            try PreKeyStore.remove(key.record.id, in: &txn)
            return key
        }.value
        let readers = try bound.fixture.readers()
        let fallbacks = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try PreKeyStore.keys(.fallback, state: .superseded, in: snapshot) + PreKeyStore.keys(.fallback, state: .published, in: snapshot)
        }
        let afterRemoval = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try PreKeyStore.key(consumed.record.id, in: snapshot)
        }

        // Assert
        #expect(generated == [[.generated(batch: firstBatch)], [.uploading(batch: firstBatch)], [.published]])
        #expect(fallbacks.map(\.publicKey) == [oldFallback.publicKey, newFallback.publicKey])
        #expect(fallbacks.map(\.phase) == [.superseded(at: published), .published])
        #expect(consumed.privateKey.secret.revealedForTest == oneTime.secret.revealedForTest)
        #expect(consumed.record.kind == .oneTime)
        guard case .confirmedAbsent = afterRemoval else {
            Issue.record("the consumed key is still stored")
            return
        }
    }

    /// A retiring outbound session refuses the successor of an encryption, so no index of a retired session
    /// is ever committed as used; the row keeps its message count.
    @Test func retiringOutboundSessionRefusesAnEncryptionSuccessor() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let room = try RoomId("!retire:example.org")
        let nid = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            _ = try OutboundMegolm.create(room: nid, in: &txn)
            try OutboundMegolmStore.markAllRetiring(in: &txn)
            return nid
        }.value

        // Act
        let outcome = await StoreOutcome.of {
            try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
                guard case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "session missing"))
                }
                let encryption = try lifted { () throws(MegolmError) in try Megolm.encrypt(stored.state, [1]) }
                return try OutboundMegolmStore.storeEncrypted(encryption.successor, room: nid, in: &txn)
            }.value
        }
        let after = try await CryptoStore.read(try bound.fixture.readers()) { snapshot throws(StoreFailure) in
            try OutboundMegolmStore.session(for: nid, in: snapshot)
        }

        // Assert
        #expect(
            outcome
                == .failed(
                    .constraint(
                        ConstraintName(kind: .storeInvariant, detail: "e2ee.outbound_megolm session is retiring; encrypt refuses it"))))
        guard case .found(let stored) = after else {
            Issue.record("the session is missing")
            return
        }
        #expect(stored.retirement == .retiring)
        #expect(stored.messages == 0)
        #expect(stored.state.nextIndex.value == 0)
        #expect(stored.rotation == (try RotationSettings(periodMilliseconds: 604_800_000, messageLimit: 100)))
    }

    /// An earlier copy of an inbound session replaces the stored ratchet, resets the backup mark and bumps
    /// the row version while provenance stays; a copy of a session the store does not hold is refused. The replacement
    /// leaves a key for the backup to upload, so its commit changes the account's `keyBackup` (the Key backup row's
    /// "N keys left" follows it), as an insert's does.
    @Test func earlierInboundCopyReplacesTheRatchetAndAnUnknownSessionIsRefused() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let outbound = try Megolm.newOutbound()
        let advanced = try Megolm.encrypt(try Megolm.encrypt(outbound, [1]).successor, [2]).successor
        let earliest = Megolm.inbound(fromOutbound: outbound)
        let later = Megolm.inbound(fromOutbound: advanced)
        let foreign = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
        let sender = InboundSender(
            curve: try Curve25519PrivateKey.generate().publicKey, user: try UserNid(1),
            claimedEd25519: try Ed25519PrivateKey.generate().publicKey)
        let room = try RoomId("!inbound:example.org")
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            _ = try InboundMegolmStore.insert(
                NewInboundSession(
                    state: later, room: try txn.intern(room), sender: sender,
                    provenance: StoredProvenance(kind: .backup, payload: ProvenancePayload(bytes: [9])), sharedHistory: .shared),
                in: &txn)
        }

        // Act
        let replacement = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try InboundMegolmStore.replaceRatchet(earliest, capability: .direct, in: &txn)
        }
        let refusal = await StoreOutcome.of {
            try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
                try InboundMegolmStore.replaceRatchet(foreign, capability: .direct, in: &txn)
            }.value
        }
        let stored = try await CryptoStore.read(try bound.fixture.readers()) { snapshot throws(StoreFailure) in
            try InboundMegolmStore.session(earliest.sessionId, in: snapshot)
        }

        // Assert
        #expect(refusal == .failed(.constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.inbound_megolm has no row for this write"))))
        guard case .found(let session) = stored else {
            Issue.record("the session is missing")
            return
        }
        #expect(later.firstKnownIndex.value == 2)
        #expect(session.state.firstKnownIndex.value == 0)
        #expect(session.state.ratchet.parts.revealedForTest == earliest.ratchet.parts.revealedForTest)
        #expect(session.capability == .direct)
        #expect(session.provenance == StoredProvenance(kind: .backup, payload: ProvenancePayload(bytes: [9])))
        #expect(session.backup == .notUploaded)
        #expect(replacement.record.changes.scopes(of: .keyBackup) == [.account])
        #expect(session.rowVersion.value == 2)
        #expect(session.sender == sender)
        #expect(session.sharedHistory == .shared)
    }

    /// A stored private key reads back with its bytes, public key and source, a replacement wins, and a
    /// removed key is confirmed absent.
    @Test func privateKeysRoundTripAndRemovalIsConfirmedAbsent() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let first = try PrivateKeyMaterial(SecretBytes(Array(repeating: 7, count: 32)))
        let second = try PrivateKeyMaterial(SecretBytes(Array(repeating: 9, count: 32)))
        let readers = try bound.fixture.readers()

        // Act
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PrivateKeyStore.store(first, as: .master, publicKey: [1], source: .generatedHere, in: &txn)
            try PrivateKeyStore.store(second, as: .master, publicKey: [2], source: .secretStorage, in: &txn)
        }
        let replaced = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try PrivateKeyStore.key(.master, in: snapshot)
        }
        let removal = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PrivateKeyStore.remove(.master, in: &txn)
        }
        let removed = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try PrivateKeyStore.key(.master, in: snapshot)
        }

        // Assert
        guard case .found(let key) = replaced else {
            Issue.record("the key is missing")
            return
        }
        #expect(key.material.secret.revealedForTest == Array(repeating: 9, count: 32))
        #expect(key.publicKey == [2])
        #expect(key.source == .secretStorage)
        #expect(removal.record.changes.scopes(of: .trust) == [.account])
        guard case .confirmedAbsent = removed else {
            Issue.record("the removed key is still stored")
            return
        }
    }
}
