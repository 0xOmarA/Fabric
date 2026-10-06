import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The restore side of key backup against tuwunel and vodozemac (C73; EI 1.27): a device that signs in and is
/// given the recovery key restores what another client backed up, and creates nothing.
@Suite(.scratchDirectory)
struct BackupRestoreIntegrationTests {
    /// Another client (vodozemac's Megolm and `PkEncryption`, uploaded with raw requests) backs up three sessions
    /// of bob's device. A fresh Fabric login reads the version and is given the backup key through the recovery
    /// key's representation: it restores the three sessions with provenance `backup(version)`, uploads nothing
    /// back, and never posts a version, so the server still holds exactly the one version with its three keys.
    /// Level L1 (tuwunel) and L2 (vodozemac made every session and ciphertext). Weaker oracle: the recovery key
    /// reaches the backup key here through `BackupKeys.adopt`, not through secret storage, whose unlock is W8.2's.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func freshLoginVerifiedByRecoveryKeyCreatesNoVersion() async throws {
        try await BackupScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            try await nio.syncOnce()
            try await scenario.device.track([bob.userID])
            let bobKeys = try #require(try await DeviceRows.keys(of: bob.userID, device: bob.deviceID, on: scenario.device))
            let key = try BackupPrivateKey.generate()
            let version = try await scenario.createVersion(for: key, as: scenario.alice)
            let room = try RoomId("!restored:example.org")
            let sessions = try await VodozemacPeer.with { oracle in
                try await BackedUpSessions.put(3, room: room, sender: bobKeys, key: key, version: version, oracle: oracle, scenario: scenario)
            }
            try await scenario.device.store.write { txn throws(StoreFailure) in _ = try txn.intern(room) }
            let recoveryInput = try BackupPrivateKey(representation: key.representation)

            // Act
            try await scenario.readVersion()
            let adoption = try await scenario.adopt(recoveryInput)
            try await scenario.device.drainJobs()

            // Assert
            await nio.stop()
            let counters = try await scenario.proxy.counters().requests
            let server = try await scenario.serverVersion(of: scenario.alice)
            let held = try await DeviceRows.provenances(of: sessions, on: scenario.device)
            #expect(adoption == .adopted(.keyMatchesTrustedKey(.userEntry)))
            #expect(counters["POST /_matrix/client/v3/room_keys/version", default: 0] == 0)
            #expect(scenario.sender.count(.putRoomKeys) == 0)
            #expect(server == ServerBackup(version: version, count: 3))
            #expect(held == Array(repeating: SessionProvenanceKind.backup, count: 3))
            #expect(try await scenario.device.eligibleCount() == 0)
        }
    }

    /// A history share runs before the full restore's first chunk: alice adopts the backup key and at once
    /// invites bob to a room, so the share fetches and restores that room first. The restore that follows still
    /// fetches the other room: both rooms' sessions (made by vodozemac, backed up by another client) are held
    /// with provenance `backup(version)`, and the restore records both rooms done with five sessions imported.
    /// Level L1 (tuwunel) and L2 (vodozemac made every session and ciphertext).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func historyShareBeforeFirstRestoreChunkLeavesOtherRoomsToTheRestore() async throws {
        try await BackupScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            try await nio.syncOnce()
            try await scenario.device.track([bob.userID])
            let bobKeys = try #require(try await DeviceRows.keys(of: bob.userID, device: bob.deviceID, on: scenario.device))
            let key = try BackupPrivateKey.generate()
            let version = try await scenario.createVersion(for: key, as: scenario.alice)
            let sharedRoom = try RoomId("!shared:example.org")
            let otherRoom = try RoomId("!other:example.org")
            let sessions = try await VodozemacPeer.with { oracle in
                RoomSessions(
                    shared: try await BackedUpSessions.put(2, room: sharedRoom, sender: bobKeys, key: key, version: version, oracle: oracle, scenario: scenario),
                    other: try await BackedUpSessions.put(3, room: otherRoom, sender: bobKeys, key: key, version: version, oracle: oracle, scenario: scenario))
            }
            try await scenario.device.store.write { txn throws(StoreFailure) in
                _ = try txn.intern(sharedRoom)
                _ = try txn.intern(otherRoom)
            }
            try await scenario.readVersion()
            _ = try await scenario.adopt(key)
            let sharing = HistorySharing(creator: scenario.device.creator)

            // Act
            try await scenario.device.store.write { txn throws(StoreFailure) in _ = try sharing.share(sharedRoom, with: bob.userID, in: &txn) }
            try await scenario.device.settle()
            try await scenario.device.drainJobs()

            // Assert
            await nio.stop()
            let shared = try await DeviceRows.provenances(of: sessions.shared, on: scenario.device)
            let other = try await DeviceRows.provenances(of: sessions.other, on: scenario.device)
            let restoreVersion = try BackupVersion(version)
            let summary = try await scenario.device.store.read { txn throws(StoreFailure) in try RestoreProgressStore.summary(restoreVersion, in: txn) }
            #expect(shared == Array(repeating: SessionProvenanceKind.backup, count: 2))
            #expect(other == Array(repeating: SessionProvenanceKind.backup, count: 3))
            #expect(summary == RestoreSummary(pending: 0, done: 2, failed: 0, imported: 5, rejected: 0))
        }
    }
}

/// The backed-up session IDs of the two rooms of the history share test.
private struct RoomSessions: Sendable {
    /// The room the share restores.
    let shared: [String]
    /// The room only the full restore fetches.
    let other: [String]
}

/// Backed-up sessions made by vodozemac and put on the server with raw requests, as another client would.
enum BackedUpSessions {
    /// Puts `count` new vodozemac sessions of `room`, claimed by `sender`, into backup `version` encrypted for
    /// `key`; returns their IDs.
    static func put(
        _ count: Int, room: RoomId, sender: DeviceKeyPair, key: BackupPrivateKey, version: String, oracle: VodozemacPeer,
        scenario: BackupScenario
    ) async throws -> [String] {
        var sessions = JSONObject()
        var ids: [String] = []
        for _ in 0..<count {
            let session = try await oracle.exportedSession()
            let plaintext: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "sender_key": .string(sender.curve25519.base64),
                "sender_claimed_keys": ["ed25519": .string(sender.ed25519.base64)], "session_key": .string(session.exported),
                "forwarding_curve25519_key_chain": [],
            ]
            sessions[JSONKey(session.sessionId)] = [
                "first_message_index": 0, "forwarded_count": 0, "is_verified": false,
                "session_data": try await oracle.encrypt(plaintext.encoded(), for: key.publicKey),
            ]
            ids.append(session.sessionId)
        }
        let body: JSONValue = ["rooms": [JSONKey(room.rawValue): ["sessions": .object(sessions)]]]
        let path = "/_matrix/client/v3/room_keys/keys"
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: path, query: ["version": version], body: body), as: scenario.alice
        ).requiring(status: 200..<300, path: path)
        return ids
    }
}

/// Reads of a device's store the backup tests assert on.
enum DeviceRows {
    /// The keys of `device` of `user` as the store holds them.
    static func keys(of user: UserId, device: DeviceId, on backup: BackupDevice) async throws -> DeviceKeyPair? {
        try await backup.store.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(user), case .found(let stored) = try DeviceStore.device(device, of: nid, in: txn) else {
                return nil
            }
            return DeviceKeyPair(curve25519: stored.curve25519, ed25519: stored.ed25519)
        }
    }

    /// The provenance kind of each of `sessions` as the store holds them; a session not held is left out.
    static func provenances(of sessions: [String], on backup: BackupDevice) async throws -> [SessionProvenanceKind] {
        try await backup.store.read { txn throws(StoreFailure) in
            var kinds: [SessionProvenanceKind] = []
            for text in sessions {
                guard let key = try? Ed25519PublicKey(base64: text),
                    case .found(let stored) = try InboundMegolmStore.session(FabricCrypto.MegolmSessionId(signingKey: key), in: txn)
                else {
                    continue
                }
                kinds.append(stored.provenance.kind)
            }
            return kinds
        }
    }
}
