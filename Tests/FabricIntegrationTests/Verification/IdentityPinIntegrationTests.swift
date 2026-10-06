import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Identity pins (EI 1.23; verification report mode 7): another user's master key is pinned on first sight, and a
/// reset of that identity shows at Fabric's next sync, without a restart. bob is a nio peer whose identity the
/// cross-signing driver publishes and replaces (with user-interactive auth); tuwunel reports the change in
/// `device_lists.changed` because bob shares an encrypted room with alice. Level L1 for the server's change
/// signal and key objects.
@Suite(.scratchDirectory)
struct IdentityPinIntegrationTests {
    /// bob's identity is pinned on first sight; bob resets it; the next sync shows the change unacknowledged, and
    /// acknowledging it pins the new key.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func peerIdentityResetShownOnNextSync() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let driver = try await scenario.driver(bob)
            _ = try await driver.identity()
            try await Self.shareEncryptedRoom(scenario, with: driver)
            try await scenario.device.track([bob.userID])
            let before = try await Self.identity(of: bob.userID, on: scenario.device)

            // Act
            let reset = try await driver.identity(password: bob.password)
            try await scenario.device.syncUntil("the reset to show") { txn throws(StoreFailure) in
                try TrustGraph.userIdentity(of: bob.userID, in: txn) != .pinned
            }
            let after = try await Self.identity(of: bob.userID, on: scenario.device)
            try await scenario.device.store.write { txn throws(StoreFailure) in
                try IdentityPins.acknowledge(bob.userID, in: &txn)
            }
            let acknowledged = try await Self.identity(of: bob.userID, on: scenario.device)
            let pinned = try await scenario.device.store.read { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(bob.userID) else { return PinLookup.confirmedAbsent }
                return try IdentityPins.pin(of: nid, in: txn)
            }

            // Assert
            await driver.nio.stop()
            #expect(before == .pinned)
            #expect(after == .changedUnacknowledged)
            #expect(acknowledged == .pinned)
            #expect(pinned == .found(StoredPin(masterKey: try Ed25519PublicKey(base64: reset.master).bytes, state: .pinned, previousKey: nil)))
        }
    }

    /// bob's identity is verified (the pin a completed verification writes, set here directly: weaker oracle for
    /// how it became verified); bob resets it; the next sync shows `verifiedThenChanged`, the stronger warning.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func verifiedPeerIdentityResetShowsVerifiedThenChanged() async throws {
        try await VerificationScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let driver = try await scenario.driver(bob)
            let first = try await driver.identity()
            try await Self.shareEncryptedRoom(scenario, with: driver)
            try await scenario.device.track([bob.userID])
            let master = try Ed25519PublicKey(base64: first.master)
            let marked = try await scenario.device.store.write { txn throws(StoreFailure) in
                try IdentityPins.markVerified(bob.userID, master: master, in: &txn)
            }

            // Act
            _ = try await driver.identity(password: bob.password)
            try await scenario.device.syncUntil("the reset to show") { txn throws(StoreFailure) in
                try TrustGraph.userIdentity(of: bob.userID, in: txn) != .verified
            }
            let after = try await Self.identity(of: bob.userID, on: scenario.device)

            // Assert
            await driver.nio.stop()
            #expect(marked == .written)
            #expect(after == .verifiedThenChanged)
        }
    }

    /// bob creates an encrypted room and invites alice, who joins on the server.
    private static func shareEncryptedRoom(_ scenario: VerificationScenario, with driver: VerifyDriver) async throws {
        let room = try await driver.nio.createRoom(name: "pins", encryption: .encrypted, invite: [scenario.alice.userID])
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: .object(JSONObject())), as: scenario.alice
        ).requiring(status: 200..<300, path: "join")
        try await scenario.device.sync()
    }

    /// The identity state of `user` on `device`.
    private static func identity(of user: UserId, on device: VerificationDevice) async throws -> UserIdentityState {
        try await device.store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: user, in: txn) }
    }
}
