import FabricAPI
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
        try await Self.see(Hoisted.bobBuilder, of: "@bob:example.org", in: room, fixture: fixture)

        // Act
        let shown = try await Self.shown("@bob:example.org", in: room, fixture: fixture)

        // Assert
        #expect(shown.name == "Bob Builder")
        #expect(shown.picture == Hoisted.bobPhoto)
    }

    /// A current member is named by the room's members, whatever an older page carried for them; a stored member event
    /// without a name names nobody, and its picture still shows.
    @Test func theRoomsMembersWinAndANamelessEventNamesNobody() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("both")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@alice:example.org", "join", name: "Alice")]))
        try await Self.see(Hoisted.oldAlice, of: "@alice:example.org", in: room, fixture: fixture)
        try await Self.see(Hoisted.namelessCarol, of: "@carol:example.org", in: room, fixture: fixture)

        // Act
        let alice = try await Self.shown("@alice:example.org", in: room, fixture: fixture)
        let carol = try await Self.shown("@carol:example.org", in: room, fixture: fixture)

        // Assert
        #expect(alice.name == "Alice")
        #expect(alice.picture == nil)
        #expect(carol.name == nil)
        #expect(carol.picture == Hoisted.carolPhoto)
    }

    /// Mallory is known only from a page, under a name that looks like Alice's, a member's (a zero-width space after
    /// it): her rows name her alone, drawn without the invisible character (`PersonName`; what tells her apart is beside
    /// the name, `PersonAsides`), and keep that name when the members arrive with her among them.
    @Test func aLookAlikeOfAMembersNameIsShownAloneAndKeptWhenTheMembersArrive() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("alike")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@alice:example.org", "join", name: "Alice")]))
        try await Self.see(#"{"membership":"join","displayname":"Alice\u200b"}"#, of: "@mallory:example.org", in: room, fixture: fixture)

        // Act
        let paged = try await Self.shown("@mallory:example.org", in: room, fixture: fixture)
        try await fixture.state(room, [try SummaryState.member(TestMember("@mallory:example.org", "join", name: "Alice\u{200B}"), in: room)])
        let loaded = try await Self.shown("@mallory:example.org", in: room, fixture: fixture)

        // Assert
        #expect(paged.name == "Alice")
        #expect(loaded.name == paged.name)
    }

    /// Pages carry each sender's member event as it stood then: Bob's newer one, from a later page, is kept when an
    /// older page comes after it, and replaced by a still newer one; a lookup of his member event now is kept against
    /// any page.
    @Test func anOlderPageNeverReplacesANewerNameOrPicture() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("pages")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@alice:example.org", "join", name: "Alice")]))
        try await Self.page(Hoisted.robert, of: "@bob:example.org", at: 2_000, in: room, fixture: fixture)

        // Act
        try await Self.page(Hoisted.bobby, of: "@bob:example.org", at: 1_000, in: room, fixture: fixture)
        let afterOlder = try await Self.shown("@bob:example.org", in: room, fixture: fixture)
        try await Self.page(Hoisted.rob, of: "@bob:example.org", at: 3_000, in: room, fixture: fixture)
        let afterNewer = try await Self.shown("@bob:example.org", in: room, fixture: fixture)
        try await Self.see(Hoisted.carolNow, of: "@carol:example.org", in: room, fixture: fixture)
        try await Self.page(Hoisted.carolThen, of: "@carol:example.org", at: 4_000, in: room, fixture: fixture)
        let carol = try await Self.shown("@carol:example.org", in: room, fixture: fixture)

        // Assert
        #expect(afterOlder.name == "Robert" && afterOlder.picture == Hoisted.robertPhoto)
        #expect(afterNewer.name == "Rob" && afterNewer.picture == Hoisted.robPhoto)
        #expect(carol.name == "Carol Now")
    }

    /// Stores `content` as `user`'s member event sent at `timestamp` (milliseconds after 1 700 000 000 000) in the
    /// `state` of a page of `room`, through the settlement every page goes through.
    static func page(_ content: String, of user: String, at timestamp: Int64, in room: RoomId, fixture: SummaryFixture) async throws {
        let json = """
            {"event_id":"$member-\(user.dropFirst())-\(timestamp)","type":"m.room.member","state_key":"\(user)","sender":"\(user)",\
            "origin_server_ts":\(1_700_000_000_000 + timestamp),"content":\(content)}
            """
        let received = ReceivedEvent(event: try RoomEvents.decode(json, in: room))
        let settlement = FetchedEventSettlement(account: SummaryFixture.me, payloads: NoStoredPayloads())
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try settlement.storeUnplaced(ReceivedRoomEvents([], room: room, wireOrder: .oldestFirst, arrival: .pagination), members: [received], in: &txn)
        }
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

    /// The name the readers give `user` in `room` (alone, `PersonName`), and their picture.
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

/// The member contents and pictures of this file's tests, whose URLs hold `//`, kept outside the test bodies (lint L9).
private enum Hoisted {
    /// Bob with a name and a picture.
    static let bobBuilder = #"{"membership":"join","displayname":"Bob Builder","avatar_url":"mxc://example.org/bob"}"#
    /// Bob's picture.
    static let bobPhoto = "mxc://example.org/bob"
    /// Alice as an older page carried her.
    static let oldAlice = #"{"membership":"join","displayname":"Old Alice","avatar_url":"mxc://example.org/old"}"#
    /// Carol with a picture and no name.
    static let namelessCarol = #"{"membership":"join","avatar_url":"mxc://example.org/carol"}"#
    /// Carol's picture.
    static let carolPhoto = "mxc://example.org/carol"
    /// Bob's picture of last month.
    static let robertPhoto = "mxc://example.org/robert"
    /// Bob's picture of this week.
    static let robPhoto = "mxc://example.org/rob"
    /// Bob as a page of last month carried him.
    static let robert = #"{"membership":"join","displayname":"Robert","avatar_url":"mxc://example.org/robert"}"#
    /// Bob as a page of three months ago carried him.
    static let bobby = #"{"membership":"join","displayname":"Bobby","avatar_url":"mxc://example.org/bobby"}"#
    /// Bob as a page of this week carried him.
    static let rob = #"{"membership":"join","displayname":"Rob","avatar_url":"mxc://example.org/rob"}"#
    /// Carol as a lookup of her member event now answered.
    static let carolNow = #"{"membership":"join","displayname":"Carol Now"}"#
    /// Carol as a page carried her.
    static let carolThen = #"{"membership":"join","displayname":"Carol Then"}"#
}
