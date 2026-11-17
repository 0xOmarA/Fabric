import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A sender the room's current members do not hold (members are loaded lazily: the sender of an older page, of a
/// message reached by a link, in a large room whose member list was never fetched) is named and pictured by the member
/// event this Mac stored for display (`member_profile_seen`), as their profile card names them; without it they showed
/// as their Matrix ID with the generated picture in their messages, the replies to them and the mentions of them.
@Suite(.scratchDirectory)
struct SeenMemberNamesTests {
    /// Bob's member event came with an older page only: his messages carry his name and his picture.
    @Test func aSenderKnownFromAPageIsNamedAndPictured() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("lazy")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@alice:example.org", "join", name: "Alice")]))
        try await Self.see(#"{"membership":"join","displayname":"Bob Builder","avatar_url":"mxc://example.org/bob"}"#, of: "@bob:example.org", in: room, fixture: fixture)

        // Act
        let shown = try await Self.shown("@bob:example.org", in: room, fixture: fixture)

        // Assert
        #expect(shown.name == "Bob Builder")
        #expect(shown.picture == "mxc://example.org/bob")
    }

    /// A current member is named by the room's members, whatever an older page carried for them; a stored member event
    /// without a name names nobody, and its picture still shows.
    @Test func theRoomsMembersWinAndANamelessEventNamesNobody() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("both")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@alice:example.org", "join", name: "Alice")]))
        try await Self.see(#"{"membership":"join","displayname":"Old Alice","avatar_url":"mxc://example.org/old"}"#, of: "@alice:example.org", in: room, fixture: fixture)
        try await Self.see(#"{"membership":"join","avatar_url":"mxc://example.org/carol"}"#, of: "@carol:example.org", in: room, fixture: fixture)

        // Act
        let alice = try await Self.shown("@alice:example.org", in: room, fixture: fixture)
        let carol = try await Self.shown("@carol:example.org", in: room, fixture: fixture)

        // Assert
        #expect(alice.name == "Alice")
        #expect(alice.picture == nil)
        #expect(carol.name == nil)
        #expect(carol.picture == "mxc://example.org/carol")
    }

    /// Stores `content` as the member event of `user` that a page or a context answer carried (`member_profile_seen`).
    static func see(_ content: String, of user: String, in room: RoomId, fixture: SummaryFixture) async throws {
        let id = try UserId(user)
        let bytes = Array(content.utf8)
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(SeenProfileWrite.insert, Parameters(roomNid, try txn.intern(id), bytes), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// The name and picture the readers give `user` in `room`.
    static func shown(_ user: String, in room: RoomId, fixture: SummaryFixture) async throws -> (name: String?, picture: String?) {
        let id = try UserId(user)
        return try await fixture.read { snapshot throws(StoreFailure) in
            let name: String? =
                switch try RoomSummaryRead.memberName(of: id, in: room, snapshot: snapshot) {
                case .named(let text): text.revealForDisplay()
                case .notNamed: nil
                }
            return (name, try RoomSummaryRead.memberAvatar(of: id, in: room, snapshot: snapshot)?.rawValue)
        }
    }
}

/// Writes a member event stored for display, as a page's settlement does.
enum SeenProfileWrite: StoreStatement {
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
