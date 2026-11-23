import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A notification names its sender as the conversation's rows name them (owner report R14: a person known only from
/// older history showed as their Matrix ID in their messages, the replies to them and the mentions of them): through
/// the shared reader (`RoomSummaryRead.memberName`), from what this Mac holds, never by asking the server while it is
/// posted. A person the room's members do not hold is named by the member event stored for display, told apart from
/// a member whose name looks like it.
@Suite(.scratchDirectory)
struct HistorySenderLabelTests {
    /// The room.
    static let room = try! RoomId("!history:example.org")
    /// A member of the room.
    static let alice = try! UserId("@alice:example.org")
    /// A person known only from a page of older history.
    static let bob = try! UserId("@bob:example.org")
    /// A person known only from a page, under a name like Alice's.
    static let mallory = try! UserId("@mallory:example.org")

    /// Bob's member event came with an older page only: his message's notification reads "Bob Builder", not his Matrix
    /// ID.
    @Test func aSenderKnownOnlyFromHistoryIsNamed() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.seeMember(Self.room, of: Self.bob, content: #"{"membership":"join","displayname":"Bob Builder"}"#)

        // Act
        try await fixture.sync(Self.room, [.text("$m", from: Self.bob, "hi", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let shown = try await fixture.presented()
        await fixture.release()

        // Assert
        guard case .message(_, let sender, _)? = shown.first?.request?.text else {
            Issue.record("expected a message text")
            return
        }
        #expect(sender == .name(UserText("Bob Builder")))
    }

    /// Mallory is known only from a page, under "Alice" with a zero-width space after it, and Alice is a member named
    /// "Alice": Mallory's notification names her alone, drawn without the invisible character (`PersonName`, lead
    /// 2026-11-23: only the conversation's sender lines and member list show the user ID).
    @Test func aLookAlikeOfAMembersNameIsShownAlone() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.nameMember(Self.room, Self.alice, "Alice")
        try await fixture.seeMember(Self.room, of: Self.mallory, content: #"{"membership":"join","displayname":"Alice​"}"#)

        // Act
        try await fixture.sync(Self.room, [.text("$m", from: Self.mallory, "hi", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let shown = try await fixture.presented()
        await fixture.release()

        // Assert
        guard case .message(_, let sender, _)? = shown.first?.request?.text else {
            Issue.record("expected a message text")
            return
        }
        #expect(sender == .name(UserText("Alice")))
    }
}

extension LedgerFixture {
    /// Stores `content` as `user`'s member event in `room` that a page of history carried (`member_profile_seen`).
    func seeMember(_ room: RoomId, of user: UserId, content: String) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(TestSeenProfileWrite.insert, Parameters(nid, try txn.intern(user), Array(content.utf8)), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Names `user`, a member of `room`, `name`, with the look-alike key the room's state writer stores and the name the
    /// summary projection computes.
    func nameMember(_ room: RoomId, _ user: UserId, _ name: String) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            let userNid = try txn.intern(user)
            try txn.execute(TestMemberName.set, Parameters(nid, userNid, name, DisplayNames.key(name)), effect: .changes([.membership: [.room(room)]]))
            try txn.execute(TestDisplayWrite.name, Parameters(nid, userNid, name), effect: .changes([.membership: [.room(room)]]))
        }
    }
}

/// Writes a member event stored for display, as a page's settlement does.
private enum TestSeenProfileWrite: StoreStatement {
    /// The row.
    case insert

    /// Room, person, content.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        VALUES (?1, ?2, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Sets a member's display name and look-alike key.
private enum TestMemberName: StoreStatement {
    /// The name.
    case set

    /// Room, user, name, key.
    typealias Bindings = Parameters<RoomNid, UserNid, String, String>

    /// The SQL.
    var sql: StaticString { "UPDATE room_member SET display_name = ?3, name_fold = ?4 WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
