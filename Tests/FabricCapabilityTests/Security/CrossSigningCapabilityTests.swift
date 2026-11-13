import FabricCore
import FabricCrypto
import FabricE2EE
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Cross-signing through the app as it ships (PLAN W15.2; trace row CAP-verification; EI 1.12, 1.23, 1.28): a new
/// account's identity is published at tuwunel and signs this Mac without a question, and a reset of the identity on
/// another device of the user (a nio device with EI's identity driver) reaches the app, whose encryption card says so.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CrossSigningCapabilityTests {
    /// Alice signs in on a server where her account has no identity: tuwunel then lists her master, self-signing and
    /// user-signing keys, the self-signing key signed by the master and her Mac's device keys signed by the self-signing
    /// key, as Bob's query reads them too; Settings › Privacy & Security says This Mac is verified.
    @Test(arguments: HomeserverKind.allCases) func crossSigningIdentityIsPublishedAndSignsThisMac(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()

            // Act
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device
            let own = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            let seenByBob = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: bob.account)

            // Assert
            let master = try #require(own.master)
            let selfSigning = try #require(own.selfSigning)
            #expect(master.usage == ["master"])
            #expect(selfSigning.usage == ["self_signing"])
            #expect(selfSigning.signatures.contains("ed25519:\(master.key)"))
            #expect(own.userSigning?.usage == ["user_signing"])
            #expect(own.userSigning?.signatures.contains("ed25519:\(master.key)") == true)
            #expect(own.deviceSignedBySelfSigning)
            #expect(seenByBob.master?.key == master.key)
            #expect(seenByBob.deviceSignedBySelfSigning)
            #expect(try app.ownIdentity() == .verified)
        }
    }

    /// Alice's identity was published by the app; then her other device (nio) resets it, publishing new keys at
    /// tuwunel: the app reads the change at its next sync and This Mac's row says the identity changed, naming the key
    /// it had and the one tuwunel now publishes.
    @Test(arguments: HomeserverKind.allCases) func crossSigningResetOnAnotherDeviceShowsTheIdentityChanged(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device
            let before = try #require(try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice).master)
            let other = try await peers.anotherDevice(of: alice)

            // Act
            let reset = try await other.publishIdentity()
            try await app.settle(identity: "the reset read by the app") {
                if case .identityChanged = $0 { true } else { false }
            }

            // Assert
            let after = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            #expect(after.master?.key == reset.master)
            #expect(after.master?.key != before.key)
            #expect(!after.deviceSignedBySelfSigning)
            guard case .identityChanged(let change) = try app.ownIdentity() else {
                Issue.record("This Mac's row does not say the identity changed")
                return
            }
            #expect(change.previous.base64 == before.key)
            #expect(change.current.base64 == reset.master)
            #expect(change.previousStanding == .verified)
        }
    }
}
