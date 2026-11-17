import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// An invitation into an encrypted room, accepted and answered at once, through the app as it ships on tuwunel and on
/// Synapse (DC 9.2, 9.4; 2026-11-15 audit, A5): Bob invites Alice, she accepts from the bar in the composer's place and
/// sends as soon as the composer is back, and the server's own copy of her message is read back and held against
/// `ClearEnvelope`, the oracle written from the specification. Whether the invitation showed the room's encryption or the
/// room turned encrypted after it, the server holds only an `m.room.encrypted` from her, with no readable words.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InvitedEncryptedCapabilityTests {
    /// The words Alice sends.
    static let words = "on my way, never in clear"
    /// The name of Alice's held syncs: from just before she accepts until her message is at the server, so all her app
    /// knows of the room when it sends is the invitation and what it reads from the server itself, never the join's sync
    /// (the long poll in flight when the hold begins is ended first, by another invitation and the time line moved past its
    /// timeout, since the listener's long polls are virtual).
    static let heldSyncs = "Alice's syncs after the invitation"

    /// The room is encrypted from its creation, so the invitation's stripped state shows it.
    @Test(arguments: HomeserverKind.allCases) func anInvitationThatShowsEncryptionIsAnsweredOnlyEncrypted(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Plans", invite: [alice.userID], encrypted: true))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)

            // Act
            let stored = try await Self.acceptAndAnswer(room, as: alice, app: app, scenario: scenario, reader: bob.account)

            // Assert
            Self.check(stored)
        }
    }

    /// The room is not encrypted when Bob invites Alice, so the invitation does not show it; Bob turns encryption on
    /// before she accepts. The app must learn the room's encryption before her first message, never guess clear.
    @Test(arguments: HomeserverKind.allCases) func aRoomThatTurnsEncryptedAfterTheInvitationIsAnsweredOnlyEncrypted(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Plans", invite: [alice.userID]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            _ = try await app.openInvite(room)
            try await bob.setState("m.room.encryption", content: ["algorithm": "m.megolm.v1.aes-sha2"], in: room)

            // Act
            let stored = try await Self.acceptAndAnswer(room, as: alice, app: app, scenario: scenario, reader: bob.account)

            // Assert
            Self.check(stored)
        }
    }

    /// Accepts `room`'s invitation from the bar, sends `words` as soon as the composer is back, and returns the server's copy
    /// of every event Alice sent into the room that is not state, once her message is among them.
    static func acceptAndAnswer(
        _ room: RoomId, as alice: TestAccount, app: CapabilityApp, scenario: CapabilityScenario, reader: TestAccount
    ) async throws -> [CapabilityStoredEvent] {
        let bar = try await app.openInvite(room)
        let server = scenario.server
        let held = try await app.listener.addRule(ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$", since: .present), .hold(name: heldSyncs, until: .release))
        _ = try await server.createRoom(as: reader, CapabilityRoomSetup(name: "Wakes the long poll in flight", invite: [alice.userID]))
        try await server.timeline.advance(by: .seconds(31))
        _ = try await app.listener.awaitPending(.holdsNamed(heldSyncs), .atLeast(1))
        await app.act { bar.accept(nil) }
        try await app.settle("the composer in the bar's place") { (try? app.window.pane.standing) == .composer }
        try await app.send(words)
        try await app.settle("her message at the server while her syncs are held", untilAsync: {
            (try? await server.storedEvents(of: room, as: reader))?.contains { $0.sender == alice.userID && $0.stateKey == nil } == true
        })
        let stored = try await server.storedEvents(of: room, as: reader).filter { $0.sender == alice.userID && $0.stateKey == nil }
        try await app.listener.removeRule(held)
        _ = try await app.listener.release(name: heldSyncs)
        return stored
    }

    /// The server holds one event from Alice, `m.room.encrypted`, showing nothing beyond the envelope.
    static func check(_ stored: [CapabilityStoredEvent]) {
        #expect(stored.map(\.type) == ["m.room.encrypted"])
        #expect(stored.flatMap { ClearEnvelope.leaks(type: $0.type, content: $0.content) }.isEmpty)
        #expect(!stored.contains { "\($0.content)".contains(words) }, "her words are readable at the server")
    }
}
