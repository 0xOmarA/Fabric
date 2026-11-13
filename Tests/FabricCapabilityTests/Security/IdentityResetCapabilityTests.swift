import FabricCore
import FabricCrypto
import FabricE2EE
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Resetting the identity from Settings › Privacy & Security, through the app as it ships against real tuwunel
/// (`end_to_end_encryption.md`: the client "can allow users to reset their Secret Storage, cross-signing keys, and key
/// backup"). What tuwunel publishes afterwards is read straight from its `/keys/query`, as Bob's nio client reads it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityResetCapabilityTests {
    /// Reset Identity… asks first, then the server's password stage; once answered, tuwunel publishes a new master key
    /// that Bob reads too, and this Mac is signed by the new self-signing key and stays verified.
    @Test func resetIdentityPublishesANewIdentityThatSignsThisMac() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device
            let before = try #require(try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).master)

            // Act
            let result = try await app.perform(.resetIdentity, password: alice.password)
            try await app.settle(identity: "This Mac verified by the new identity") { $0 == .verified }
            let after = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            let seenByBob = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: bob.account)

            // Assert
            #expect(result.succeeded)
            #expect(after.master != nil)
            #expect(after.master?.key != before.key)
            #expect(after.deviceSignedBySelfSigning)
            #expect(seenByBob.master?.key == after.master?.key)
            #expect(try app.ownIdentity() == .verified)
        }
    }
}
