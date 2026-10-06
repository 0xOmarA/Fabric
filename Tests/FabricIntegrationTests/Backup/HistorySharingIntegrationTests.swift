import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// History sharing between users against tuwunel, nio and a second Fabric device (EI 1.30; spec "Sharing keys
/// between users", S6).
@Suite(.scratchDirectory)
struct HistorySharingIntegrationTests {
    /// Alice (Fabric) holds three shareable and two unshareable sessions of a room whose history is `shared`, and
    /// invites bob, who has a nio device cross-signed by his identity and a Fabric device that is not. The nio
    /// device receives the bundle over Olm with `sender_device_keys`, downloads and opens it with nio's
    /// `decrypt_attachment`, and finds exactly the three shareable sessions in `room_keys` and the two others in
    /// `withheld` with `m.history_not_shared`; the uncross-signed Fabric device receives nothing. Once bob
    /// cross-signs it, a second share reaches it too: it keeps the bundle until the join from alice's invite is
    /// reported, then imports exactly the three shareable sessions with provenance `historyBundle(alice)`.
    /// Level L1 (tuwunel media and to-device, nio's Olm and attachment cipher) and L3 (the bundle parsed from the
    /// spec text by the nio extension).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func inviteeGetsSharedHistoryOnly() async throws {
        try await HistoryScenario.with { scenario in
            // Arrange
            let alice = try await scenario.register("alice")
            let bob = try await scenario.register("bob")
            let bobFabric = try await scenario.secondDevice(of: bob)
            let sender = try await scenario.device(for: alice, key: "0123456789abcdef0123456789abcdef")
            let receiver = try await scenario.device(for: bobFabric, key: "fedcba9876543210fedcba9876543210")
            let nio = try await scenario.nio(bob)
            _ = try await nio.peer.send("ext_ei_bundle_count", [:])
            _ = try await nio.peer.send("ext_ei_verify_identity", ["sign_self": true])
            let room = try RoomId("!history:example.org")
            let shared = try await SessionSeeds.plant(3, in: room, on: sender, shared: .shared)
            let unshared = try await SessionSeeds.plant(2, in: room, on: sender, shared: .notShared)
            let sharing = HistorySharing(creator: sender.creator)
            try await sender.store.write { txn throws(StoreFailure) in _ = try sharing.share(room, with: bob.userID, in: &txn) }
            try await sender.settle()
            let first = try await nio.peer.send("ext_ei_bundle_await", ["timeout_s": 60])
            try await receiver.sync()
            let beforeSigning = try await PendingBundles.state(room: room, inviter: alice.userID, on: receiver)

            // Act
            _ = try await nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(bobFabric.deviceID.rawValue)])
            try await sender.store.write { txn throws(StoreFailure) in _ = try sharing.share(room, with: bob.userID, in: &txn) }
            try await sender.settle()
            try await receiver.sync()
            let afterNotice = try await PendingBundles.state(room: room, inviter: alice.userID, on: receiver)
            try await receiver.track([alice.userID])
            guard case .known(let now) = receiver.clock.now() else {
                throw HistoryTestError.clockUnknown
            }
            let accepted = try await receiver.store.write { txn throws(StoreFailure) in
                try HistoryBundles.joined(room, invitedBy: alice.userID, at: now, in: &txn)
            }
            try await receiver.drainJobs()

            // Assert
            await nio.stop()
            let firstKeys = try first.member("room_keys").elements().map { try $0.decode(String.self, at: "session_id") }
            let firstWithheld = try first.member("withheld").elements().map {
                WithheldEntry(session: try $0.decode(String.self, at: "session_id"), code: try $0.decode(String.self, at: "code"))
            }
            let imported = try await DeviceRows.provenances(of: shared, on: receiver)
            let leaked = try await DeviceRows.provenances(of: unshared, on: receiver)
            #expect(try first.decode(String.self, at: "room_id") == room.rawValue)
            #expect(try first.decode(Bool.self, at: "sender_device_keys"))
            #expect(Set(firstKeys) == Set(shared))
            #expect(Set(firstWithheld) == Set(unshared.map { WithheldEntry(session: $0, code: "m.history_not_shared") }))
            #expect(beforeSigning == nil)
            #expect(afterNotice == .stored)
            #expect(accepted)
            #expect(imported == Array(repeating: .historyBundle, count: 3))
            #expect(leaked.isEmpty)
            #expect(try await PendingBundles.state(room: room, inviter: alice.userID, on: receiver) == .imported)
        }
    }
}

/// One `withheld` entry of a bundle.
private struct WithheldEntry: Hashable, Sendable {
    /// The session.
    let session: String
    /// The code.
    let code: String
}

/// Reads of a device's received bundles.
private enum PendingBundles {
    /// The state of the bundle `inviter` sent for `room`, if one is held.
    static func state(room: RoomId, inviter: UserId, on device: BackupDevice) async throws -> BundleState? {
        try await device.store.read { txn throws(StoreFailure) in
            guard case .interned(let roomNid) = try txn.lookup(room), case .interned(let inviterNid) = try txn.lookup(inviter) else {
                return nil
            }
            return try PendingBundleStore.bundle(room: roomNid, inviter: inviterNid, in: txn)?.state
        }
    }
}

/// Why the history test stopped.
private enum HistoryTestError: Error {
    /// The receiving device has not seen the homeserver's clock.
    case clockUnknown
}
