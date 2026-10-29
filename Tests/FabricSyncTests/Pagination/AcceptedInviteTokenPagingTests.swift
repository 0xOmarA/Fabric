import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 9.9's accepted third-party invitation tokens from responses fetched outside the stream: a scrollback page and a
/// `/context` answer record the tokens of the member events they carry, whether in the page's events or in its lazily
/// loaded `state`, and whether in the content or in `unsigned.prev_content`. Answers are scripted.
@Suite(.serialized, .scratchDirectory)
struct AcceptedInviteTokenPagingTests {
    /// A page above the live sync's gap carries Carol's join with `tok-page` among its events and, in `state`, Dave's
    /// leave whose `prev_content` is the join with `tok-state`: both tokens are recorded.
    @Test func scrollbackPageRecordsTheTokensOfItsMemberEvents() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "sb", head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let carol = Self.member("$carol-page", in: fixture.room.room, user: "@carol:server.example", content: Self.boundJoin("tok-page", user: "@carol:server.example"), previous: nil)
        let dave = Self.member(
            "$dave-left", in: fixture.room.room, user: "@dave:server.example", content: #"{"membership":"leave"}"#, previous: Self.boundJoin("tok-state", user: "@dave:server.example"))
        let page = try JSONDocument.parse(Array(#"{"start":"t21","end":"t20","chunk":[\#(carol)],"state":[\#(dave)]}"#.utf8)).root.value()
        await fixture.server.script(.messages, .body(page))

        // Act
        _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(1)))
        let tokens = try await Self.tokens(fixture)

        // Assert
        #expect(tokens == ["tok-page", "tok-state"])
    }

    /// Opening a permalink to Carol's join, which carries `tok-ctx`, fetches its `/context`, whose `state` holds Erin's
    /// member event with `tok-erin` in its `prev_content`: both tokens are recorded.
    @Test func contextAnswerRecordsTheTokensOfItsMemberEvents() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "cx", head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let focus = Self.member("$carol-ctx", in: fixture.room.room, user: "@carol:server.example", content: Self.boundJoin("tok-ctx", user: "@carol:server.example"), previous: nil)
        let erin = Self.member(
            "$erin-named", in: fixture.room.room, user: "@erin:server.example", content: #"{"membership":"join","displayname":"Erin"}"#,
            previous: Self.boundJoin("tok-erin", user: "@erin:server.example"))
        let answer = try JSONDocument.parse(
            Array(#"{"event":\#(focus),"events_before":[],"events_after":[],"state":[\#(erin)],"start":"c1","end":"c2"}"#.utf8)).root.value()
        await fixture.server.script(.context, .body(answer))

        // Act
        _ = await fixture.controller.paginate(.focus(fixture.room.room, try EventId("$carol-ctx")))
        let tokens = try await Self.tokens(fixture)

        // Assert
        #expect(tokens == ["tok-ctx", "tok-erin"])
    }

    /// The room's accepted tokens.
    static func tokens(_ fixture: PaginationFixture) async throws -> Set<String> {
        let room = fixture.room.room
        return try await fixture.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: room, in: snapshot).acceptedTokens }
    }

    /// A join content of `user` bound to the invitation of `token`.
    static func boundJoin(_ token: String, user: String) -> String {
        #"{"membership":"join","third_party_invite":{"display_name":"x…","signed":{"mxid":"\#(user)","token":"\#(token)","signatures":{}}}}"#
    }

    /// `user`'s member event `id` in `room` with `content`, and `previous` as its `unsigned.prev_content` when given.
    static func member(_ id: String, in room: RoomId, user: String, content: String, previous: String?) -> String {
        let unsigned = previous.map { #","unsigned":{"prev_content":\#($0)}"# } ?? ""
        return #"{"event_id":"\#(id)","room_id":"\#(room.rawValue)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1500,"content":\#(content)\#(unsigned)}"#
    }
}
