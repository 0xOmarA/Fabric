import FabricCore
import FabricCrypto
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// The authenticity of message notifications through the production composition (PN 1.7.10, CR-W7-22; spec
/// `end_to_end_encryption.md` lines 81 to 91; owner decision 16, answer 5): with the ledger `AccountComposition`
/// registers and EI's real decryption, a message from a session another user's cross-signed device created notifies
/// with the warning naming that user, a message from a device its owner has not cross-signed notifies without its
/// text, and a message from a cross-signed device of its sender keeps its preview.
@Suite(.scratchDirectory)
struct NotificationAuthenticityCompositionTests {
    /// The room.
    static let room = try! RoomId("!bridged:fabric.test")
    /// The claimed sender.
    static let carol = try! UserId("@carol:fabric.test")
    /// Another member, so the room is a group.
    static let dave = try! UserId("@dave:fabric.test")
    /// The bridge.
    static let bridge = try! UserId("@bridge:fabric.test")

    /// A message from carol in a Megolm session created by the bridge's cross-signed device notifies with the warning
    /// naming the bridge above its text.
    @Test func bridgedEncryptedMessageNotifiesWithTheWarning() async throws {
        // Arrange
        let unit = try await ComposedAccountUnit.make()
        try await unit.join(Self.room, members: [Self.carol, Self.dave])
        let secrets = try OlmAccountSecrets.generate()
        let identity = try UnitCrossSigning.create(for: Self.bridge)
        let device = try identity.deviceKeys(try DeviceId("BRIDGE"), secrets: secrets, crossSigned: true)
        try await unit.write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in try identity.install([device], in: &txn) }
        var session = try Megolm.newOutbound()
        try await unit.deliver(
            session, in: Self.room, creator: Self.bridge, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey,
            evidence: .device(try DeviceId("BRIDGE"), curve25519: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey))

        // Act
        try await unit.placeEncrypted("$bridged:fabric.test", body: "hello from the bridge", from: Self.carol, in: Self.room, session: &session)
        let texts = try await unit.messageTexts()

        // Assert
        #expect(texts.count == 1)
        guard case .messageViaOtherUsersDevice(_, _, let owner, .text(let preview))? = texts.first else {
            Issue.record("the notification carries no warning: \(texts)")
            return
        }
        #expect(owner.user == Self.bridge)
        #expect(preview.revealForDisplay() == "hello from the bridge")
    }

    /// A message from a device of carol's that no one cross-signed notifies with the sentence and no preview.
    @Test func unverifiedDeviceMessageNotifiesWithoutItsText() async throws {
        // Arrange
        let unit = try await ComposedAccountUnit.make()
        try await unit.join(Self.room, members: [Self.carol, Self.dave])
        let secrets = try OlmAccountSecrets.generate()
        var session = try Megolm.newOutbound()
        try await unit.deliver(
            session, in: Self.room, creator: Self.carol, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey))

        // Act
        try await unit.placeEncrypted("$unverified:fabric.test", body: "secret plans", from: Self.carol, in: Self.room, session: &session)
        let texts = try await unit.messageTexts()

        // Assert
        #expect(texts.count == 1)
        guard case .messageFromUnverifiedDevice? = texts.first else {
            Issue.record("the notification is not withheld: \(texts)")
            return
        }
    }

    /// A message from carol's own device, cross-signed by carol, keeps its preview with no warning.
    @Test func crossSignedSenderDeviceKeepsThePreview() async throws {
        // Arrange
        let unit = try await ComposedAccountUnit.make()
        try await unit.join(Self.room, members: [Self.carol, Self.dave])
        let secrets = try OlmAccountSecrets.generate()
        let identity = try UnitCrossSigning.create(for: Self.carol)
        let device = try identity.deviceKeys(try DeviceId("CAROL"), secrets: secrets, crossSigned: true)
        try await unit.write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in try identity.install([device], in: &txn) }
        var session = try Megolm.newOutbound()
        try await unit.deliver(
            session, in: Self.room, creator: Self.carol, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey,
            evidence: .device(try DeviceId("CAROL"), curve25519: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey))

        // Act
        try await unit.placeEncrypted("$plain:fabric.test", body: "lunch at noon", from: Self.carol, in: Self.room, session: &session)
        let texts = try await unit.messageTexts()

        // Assert
        #expect(texts.count == 1)
        guard case .message(_, _, .text(let preview))? = texts.first else {
            Issue.record("the notification lost its preview: \(texts)")
            return
        }
        #expect(preview.revealForDisplay() == "lunch at noon")
    }
}
