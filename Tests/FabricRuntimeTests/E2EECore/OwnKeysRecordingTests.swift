import CryptoKit
import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The own keys an identity operation reads with its own `/keys/query` (EI 1.14, 1.23, 1.28; the audit's C-9): stored as
/// the device-list query stores an answer, never over a list a later answer holds, and with the master key compared with
/// its pin. Before, the operation stored them outside the device list's generation guard and without the pin.
@Suite(.scratchDirectory)
struct OwnKeysRecordingTests {
    /// The operation records the own list's generation; the device-list query then applies a newer answer; the
    /// operation's read, issued before it, is not stored, and the newer master stands.
    @Test func anOlderOwnKeysReadNeverReplacesANewerAnswer() async throws {
        // Arrange
        let store = try await CoreUnitStore.make()
        let own = store.own.user
        let older = try OwnAnswer.random(for: own)
        let newer = try OwnAnswer.random(for: own)
        let creator = IntentCreator(kinds: store.kinds)
        let issued = try await store.write { txn throws(StoreFailure) in
            _ = try DeviceTracker(creator: creator).track([own], in: &txn)
            return try OwnKeysRecording.generation(of: own, in: txn)
        }
        try await store.write { txn throws(StoreFailure) in
            _ = try TrackedUserStore.markDirty(own, nid: try txn.intern(own), in: &txn)
            _ = try DeviceQueryApplication.apply(newer.result, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
        }

        // Act
        let stored = try await store.write { txn throws(StoreFailure) in
            try OwnKeysRecording.store(older.result, of: own, issuedAt: issued, in: &txn)
        }
        let master = try await Self.master(of: own, on: store)

        // Assert
        #expect(issued != nil)
        #expect(!stored)
        #expect(master == newer.master)
    }

    /// No answer overtook the operation's read: its keys are stored, and the master, which differs from the one pinned
    /// at first sight and which this Mac does not hold, reads as a change waiting for acknowledgement.
    @Test func anOwnKeysReadNoAnswerOvertookIsStoredAndComparedWithThePin() async throws {
        // Arrange
        let store = try await CoreUnitStore.make()
        let own = store.own.user
        let first = try OwnAnswer.random(for: own)
        let changed = try OwnAnswer.random(for: own)
        let creator = IntentCreator(kinds: store.kinds)
        let issued = try await store.write { txn throws(StoreFailure) in
            _ = try DeviceTracker(creator: creator).track([own], in: &txn)
            _ = try DeviceQueryApplication.apply(first.result, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
            return try OwnKeysRecording.generation(of: own, in: txn)
        }

        // Act
        let stored = try await store.write { txn throws(StoreFailure) in
            try OwnKeysRecording.store(changed.result, of: own, issuedAt: issued, in: &txn)
        }
        let master = try await Self.master(of: own, on: store)
        let pin = try await store.read { snapshot throws(StoreFailure) -> PinState? in
            guard case .interned(let nid) = try snapshot.lookup(own), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return pin.state
        }

        // Assert
        #expect(stored)
        #expect(master == changed.master)
        #expect(pin == .changedUnacknowledged)
    }

    /// The stored master key of `user`, its public key's bytes.
    static func master(of user: UserId, on store: CoreUnitStore) async throws -> [UInt8]? {
        try await store.read { snapshot throws(StoreFailure) -> [UInt8]? in
            guard case .interned(let nid) = try snapshot.lookup(user), case .found(let key) = try CrossSigningKeys.key(.master, of: nid, in: snapshot) else {
                return nil
            }
            return key.publicKey
        }
    }
}

/// An own `/keys/query` answer listing a fresh master key and no device.
struct OwnAnswer {
    /// The answer.
    let result: DeviceKeysQueryResult
    /// The master key's public bytes.
    let master: [UInt8]

    /// An answer for `user` with a new random master key.
    static func random(for user: UserId) throws -> OwnAnswer {
        let bytes = Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let key = try Ed25519PublicKey(validating: bytes).base64
        let text = #"{"user_id":"\#(user.rawValue)","usage":["master"],"keys":{"ed25519:\#(key)":"\#(key)"}}"#
        let decoded = Decoded<CrossSigningKeyObject>.decode(from: try JSONDocument.parse(Array(text.utf8)).root)
        return OwnAnswer(
            result: DeviceKeysQueryResult(failedServers: [], devices: [user: [:]], masterKeys: [user: decoded], selfSigningKeys: [:], userSigningKeys: [:]),
            master: bytes)
    }
}
