import FabricAPI
import FabricCore
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A room this account was invited to (DC 9.2, 9.4; 2026-11-15 audit, A5): an invitation whose stripped state shows
/// `m.room.encryption` makes the room expected encrypted in the transaction that records it
/// (`OwnMembershipWriter.replaceInvite`), so no later source confirms it unencrypted and the last check before a send
/// refuses clear bytes for it; an invitation that does not show encryption decides nothing, and a send into the room
/// joined from it waits for the room's own state before its first message, never guessing clear.
@Suite(.scratchDirectory)
struct InvitedEncryptedTests {
    /// The room of the invitation.
    static let room = try! RoomId("!invited:example.org")
    /// Who invited the account.
    static let inviter = "@carol:example.org"

    /// The invitation shows encryption; the account joins and the join's complete snapshot lacks the encryption event (a
    /// server that left it out): the room stays expected encrypted, its encryption is not confirmed absent, the send's gate
    /// waits for the encryption event, and plaintext for it is refused.
    @Test func anInvitationThatShowsEncryptionKeepsTheRoomFromEverReadingUnencrypted() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.invite(Self.room, stripped: [Self.encryptionStripped, Self.ownInvite])
        let expectedAtInvite = try await Self.isExpected(harness)

        // Act
        try await harness.join(Self.room, state: try EncryptedCreationOrderTests.midCreation(of: Self.room))
        let encryption = try await Self.encryption(harness)
        let payload = try Self.payload()
        let verdict = try await harness.write { txn throws(StoreFailure) in try SendGate(context: harness.context).evaluate(payload, in: txn) }
        let refused = await ClearSendGuard(readers: harness.readers).refuses(Self.room)

        // Assert
        #expect(expectedAtInvite)
        #expect(try await Self.isExpected(harness))
        if case .unencrypted = encryption {
            Issue.record("a snapshot without the encryption event confirmed the room unencrypted")
        }
        #expect(verdict == .fetchEncryption, "the send asks the room's state, never plans plaintext")
        #expect(refused)
    }

    /// The invitation does not show encryption: it decides nothing. The join's complete snapshot without the event then
    /// confirms the room unencrypted, and the last check lets plaintext out.
    @Test func anInvitationThatDoesNotShowEncryptionDecidesNothing() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.invite(Self.room, stripped: [Self.ownInvite])
        let expectedAtInvite = try await Self.isExpected(harness)

        // Act
        try await harness.join(Self.room, state: try EncryptedCreationOrderTests.midCreation(of: Self.room))
        let encryption = try await Self.encryption(harness)
        let refused = await ClearSendGuard(readers: harness.readers).refuses(Self.room)

        // Assert
        #expect(!expectedAtInvite)
        #expect(try await !Self.isExpected(harness))
        guard case .unencrypted = encryption else {
            Issue.record("the complete snapshot did not confirm the room unencrypted: \(encryption)")
            return
        }
        #expect(!refused)
    }

    /// An `m.room.encryption` in the stripped state under another state key is not the room's encryption: the
    /// invitation decides nothing by it.
    @Test func anEncryptionEventUnderAnotherStateKeyIsNotTheRooms() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let elsewhere = #"{"type":"m.room.encryption","state_key":"other","sender":"\#(Self.inviter)","content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#

        // Act
        try await harness.invite(Self.room, stripped: [elsewhere, Self.ownInvite])

        // Assert
        #expect(try await !Self.isExpected(harness))
    }

    /// The invitation's stripped state does not show encryption and the room turns out to be encrypted. The account
    /// accepts and sends at once; the join's sync shows the room's members but not its encryption (an incremental
    /// `state_after`, not a complete snapshot). The send asks the room's state before its first message instead of
    /// guessing clear; the answer is the encryption event, and the message is planned encrypted, nothing sent in clear.
    @Test func aRoomInvitedWithoutEncryptionShownIsAskedBeforeTheFirstSendAndPlannedEncrypted() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.createOlmAccount()
        try await harness.invite(Self.room, stripped: [Self.ownInvite])
        let read =
            "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""), format: .event)))"
        harness.server.script(
            read,
            first: [
                .json(
                    #"{"type":"m.room.encryption","state_key":"","event_id":"$encryption-invited","room_id":"\#(Self.room.rawValue)","sender":"\#(Self.inviter)","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#
                )
            ])
        let send = try EncryptedCreationOrderTests.text("on my way", in: Self.room)
        try await harness.submit(send)
        try await harness.settle()
        let putsBeforeTheJoin = harness.server.puts

        // Act
        let me = SendHarness.me.rawValue
        let joined = try RoomEvents.join(
            RoomEvents.after([
                try RoomEvents.state("m.room.member", me, #"{"membership":"join"}"#, id: "$me-invited", sender: me, in: Self.room),
                try RoomEvents.state("m.room.member", Self.inviter, #"{"membership":"join"}"#, id: "$carol-invited", sender: Self.inviter, in: Self.room),
            ]), in: Self.room)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(Self.room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: SendHarness.me).apply(joined, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        let encryptionAtJoin = try await Self.encryption(harness)
        try await harness.settle()
        let encryption = try await Self.encryption(harness)

        // Assert
        #expect(putsBeforeTheJoin.isEmpty, "nothing leaves before the join")
        #expect(encryptionAtJoin == .unknown, "the join's sync did not decide the room's encryption")
        #expect(harness.server.requests.contains(read), "the room's encryption was asked")
        #expect(harness.server.puts.isEmpty, "nothing left in clear")
        guard case .encrypted = encryption else {
            Issue.record("the room's answer was not recorded: \(encryption)")
            return
        }
        #expect(try await EncryptedCreationOrderTests.isPlannedEncrypted(harness))
    }

    /// A valid `m.room.encryption` in the stripped state.
    static let encryptionStripped =
        #"{"type":"m.room.encryption","state_key":"","sender":"\#(inviter)","content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#
    /// The account's own invitation in the stripped state.
    static let ownInvite =
        #"{"type":"m.room.member","state_key":"\#(SendHarness.me.rawValue)","sender":"\#(inviter)","content":{"membership":"invite"}}"#

    /// Whether the room is expected encrypted.
    static func isExpected(_ harness: SendHarness) async throws -> Bool {
        try await harness.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return false
            }
            return try ExpectedEncryption.isExpected(nid, in: snapshot)
        }
    }

    /// The room's stored encryption.
    static func encryption(_ harness: SendHarness) async throws -> RoomEncryption {
        try await harness.read { snapshot throws(StoreFailure) in try RoomFacts(account: SendHarness.me).encryption(of: room, in: snapshot) }
    }

    /// A text send's payload into the room.
    static func payload() throws -> SendRoomEventPayload {
        SendRoomEventPayload(
            room: room, lane: .room, transaction: .generate(), eventType: try EventType("m.room.message"), target: .none, media: .none, stage: .fresh)
    }
}
