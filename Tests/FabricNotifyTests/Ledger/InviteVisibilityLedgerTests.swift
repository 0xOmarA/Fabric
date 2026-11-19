import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The ledger's invite candidates read DC 9.2's `InviteVisibility`, the predicate the room list reads: while
/// `m.invite_permission_config` blocks invitations an invite never notifies, and a shown invite is withdrawn when the
/// block arrives (PN 1.7.3 "Other sources", 1.7.8).
@Suite(.scratchDirectory)
struct InviteVisibilityLedgerTests {
    /// The inviter.
    static let bob = try! UserId("@bob:example.org")
    /// The room the user is invited to.
    static let room = try! RoomId("!invite:example.org")

    /// Control: with nothing blocking, an invite committed by a live sync segment is shown and presented once.
    @Test func inviteFromAVisibleInviterIsShown() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()

        // Act
        try await fixture.invite(Self.room, from: Self.bob)
        let candidates = try await fixture.candidates(Self.room)
        let presented = try await fixture.presented()

        // Assert
        #expect(candidates.map(\.state) == [.shown(.individual)])
        #expect(candidates.map(\.inviteEpoch) == [2])
        #expect(presented.map(\.row.state) == [.pending])
    }

    /// While invitations are blocked, the invite gets its candidate row but is suppressed: nothing is presented.
    @Test func blockedInvitationsProduceNoInviteNotification() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.setGlobalAccountData("m.invite_permission_config", content: #"{"default_action":"block"}"#)

        // Act
        try await fixture.invite(Self.room, from: Self.bob)
        let candidates = try await fixture.candidates(Self.room)
        let presented = try await fixture.presented()

        // Assert
        #expect(candidates.map(\.state) == [.suppressed(.notApplicable)])
        #expect(presented.isEmpty)
    }

    /// Blocking invitations after an invite was shown withdraws its notification; lifting the block brings nothing
    /// back, since a withdrawn notification is never shown again.
    @Test func blockingInvitationsWithdrawsTheShownInvite() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.invite(Self.room, from: Self.bob)

        // Act
        try await fixture.setGlobalAccountData("m.invite_permission_config", content: #"{"default_action":"block"}"#)
        let blocked = try await fixture.candidates(Self.room)
        let presented = try await fixture.presented()
        try await fixture.setGlobalAccountData("m.invite_permission_config", content: #"{}"#)
        let allowed = try await fixture.candidates(Self.room)

        // Assert
        #expect(blocked.map(\.state) == [.withdrawn(.inviteHidden)])
        #expect(presented.map(\.row.state) == [.withdrawn])
        #expect(allowed.map(\.state) == [.withdrawn(.inviteHidden)])
    }
}

/// Invites and account data written the way DC's writers write them.
extension LedgerFixture {
    /// Commits, in a live sync segment, the user's transition into `invite` (membership epoch 2) with the stripped
    /// state `inviter` sent (`events`, by default the user's own member event alone): the room's meta row and its
    /// `room_invite` row.
    func invite(_ room: RoomId, from inviter: UserId, events: [String]? = nil) async throws {
        let own = #"{"type":"m.room.member","state_key":"\#(Self.me.rawValue)","sender":"\#(inviter.rawValue)","content":{"membership":"invite"}}"#
        let stripped = Array("[\((events ?? [own]).joined(separator: ","))]".utf8)
        try await write(LedgerOrigins.live()) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            let inviterNid = try txn.intern(inviter)
            let marks = StatementEffect.changes([.membership: [.room(room)], .timeline: [.room(room)]])
            try txn.execute(TestMetaInsert.joined, Parameters(nid, OwnMembership.invited.rawValue, Int64(2)), effect: marks)
            try txn.execute(TestInviteInsert.row, Parameters(nid, stripped, inviterNid), effect: marks)
        }
    }

    /// Replaces the global account-data document of `type` with `content`, marking the account as DC's head writer does.
    func setGlobalAccountData(_ type: String, content: String) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestGlobalAccountDataUpsert.document, Parameters(type, Array(content.utf8)), effect: .changes([.accountData: [.account]]))
        }
    }
}

/// Inserts an invite's `room_invite` row.
private enum TestInviteInsert: StoreStatement {
    /// The row.
    case row

    /// Room, stripped state, inviter.
    typealias Bindings = Parameters<RoomNid, [UInt8], UserNid>

    /// The SQL; kind 1 is an invite.
    var sql: StaticString {
        "INSERT INTO room_invite (room_nid, kind, stripped, inviter_nid, digest, received_commit) VALUES (?1, 1, ?2, ?3, x'00', 0)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Upserts one global account-data document.
private enum TestGlobalAccountDataUpsert: StoreStatement {
    /// The document.
    case document

    /// Type and content.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 0)
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
