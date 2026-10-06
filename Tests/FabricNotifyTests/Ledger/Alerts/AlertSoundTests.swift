import FabricCore
import FabricNotify
import FabricTestScratchTesting
import Testing

/// The sound rule of PN 1.7.4 step 9 across the ledger's pass and the alert sources' pass of one transaction: among
/// the transaction's live presents at most one sounds.
@Suite(.scratchDirectory)
struct AlertSoundTests {
    /// The direct peer, who sends the message.
    static let alice = try! UserId("@alice:example.org")
    /// The peer who asks for verification.
    static let bob = try! UserId("@bob:example.org")
    /// Bob's device.
    static let bobDevice = try! DeviceId("BOBDEV")
    /// The direct room of the user and Alice.
    static let room = try! RoomId("!direct:example.org")
    /// The homeserver's time.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// A sync batch carrying a sounding live message and a new to-device verification request presents both, the
    /// message with its sound and the request silently; a later batch carrying only a request presents it with the
    /// standard sound.
    @Test func verificationRequestInABatchWithASoundingMessageIsSilent() async throws {
        // Arrange
        let fixture = try await AlertFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.alice])
        let first = TestFlow.request("first", from: Self.bob, device: Self.bobDevice, expiresAt: Self.start.advanced(by: .seconds(600)))
        let second = TestFlow.request("second", from: Self.bob, device: Self.bobDevice, expiresAt: Self.start.advanced(by: .seconds(600)))

        // Act
        try await fixture.liveSync(Self.room, [.text("$m1", from: Self.alice, "hello")], flows: [first])
        try await fixture.flow(second)
        let sounds = try await fixture.sounds()
        await fixture.release()

        // Assert
        #expect(
            sounds == [
                PresentedSound(category: .message, sound: .standard), PresentedSound(category: .verificationRequest, sound: .none),
                PresentedSound(category: .verificationRequest, sound: .standard),
            ])
    }
}
