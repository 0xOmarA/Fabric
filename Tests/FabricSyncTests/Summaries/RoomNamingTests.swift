import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 10.2's display-name rules through the real summary projection (unit variant of the integration test
/// that cross-checks tuwunel's names). Weaker oracle: expected names follow the spec's algorithm ("Calculating
/// the display name for a room" and for a user) worked by hand.
@Suite(.scratchDirectory)
struct RoomNamingTests {
    /// Each fixture room gets the name DC 10.2's first applicable rule gives: the trimmed name, the alias when
    /// the name is blank, heroes by user ID with disambiguated names and the count of further members, the
    /// server's heroes and counts while the member list is partial, "empty" with former members, the inviter of
    /// an invite, and the room ID when nothing is known.
    @Test(arguments: NamingCase.allCases)
    func nameFallbacksAliasHeroesEmptyWas(_ row: NamingCase) async throws {
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make(row.rawValue)

        try await row.drive(fixture, room: room)
        let summary = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        #expect(summary?.displayName == row.expected(room), "\(row)")
        #expect(summary?.health == .healthy)
        #expect(audit.isEmpty, "\(row): \(audit)")
    }

    @Test func aCompleteGroupKeepsItsInvitedAndJoinedNamesWhenServerHeroesChange() async throws {
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("group")
        let expected = RoomDisplayName.heroes([UserText("Jun"), UserText("Maya")], others: 0)
        for joined in [false, true] {
            let people = [
                TestMember("@maya:example.org", "join", name: "Maya"),
                TestMember("@jun:example.org", joined ? "join" : "invite", name: "Jun"),
            ]
            try await fixture.join(room, state: try SummaryState.room(room, members: people))
            let heroes = joined ? #"["@maya:example.org","@jun:example.org"]"# : #"["@maya:example.org"]"#
            try await fixture.setHint(room, heroes: heroes, joined: joined ? 3 : 2, invited: joined ? 0 : 1)
            let summary = try await fixture.summary(room)
            #expect(summary?.displayName == expected)
        }
    }

    /// An invitation that ends before the user joined (withdrawn or declined) keeps naming its room by the name its
    /// stripped state gave: the conversation still shown once it ended reads its name, not an opaque ID (C-380: the
    /// invite's stripped state was deleted on the way out of invited, and a room never joined has no stored name).
    @Test func aWithdrawnInvitationKeepsTheRoomsName() async throws {
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("withdrawn")
        try await fixture.invite(
            room,
            stripped: [
                #"{"type":"m.room.name","state_key":"","sender":"@bob:example.org","content":{"name":"Budget review"}}"#,
                #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#,
            ])
        let invited = try await fixture.summary(room)

        try await fixture.leave(room, [try SummaryState.member(TestMember("@me:example.org", "leave", name: "Me"), in: room)])
        let left = try await fixture.summary(room)

        #expect(invited?.displayName == .named(UserText("Budget review")), "\(String(describing: invited?.displayName))")
        #expect(left?.displayName == .named(UserText("Budget review")), "\(String(describing: left?.displayName))")
    }

    /// An accepted invitation keeps its title until a complete joined snapshot supplies the authoritative state.
    @Test func acceptedInvitationKeepsItsNameUntilJoinedStateArrives() async throws {
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("accepted")
        try await fixture.invite(room, stripped: [
            #"{"type":"m.room.name","state_key":"","sender":"@bob:example.org","content":{"name":"Project planning"}}"#,
            #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#,
        ])

        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: SummaryFixture.me).applyOwnMembership(.joined, room: room, in: &txn)
        }
        let accepted = try await fixture.summary(room)
        try await fixture.join(room, state: try SummaryState.room(room))
        let synced = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        #expect(accepted?.displayName == .named(UserText("Project planning")))
        #expect(synced != nil && synced?.displayName != accepted?.displayName)
        #expect(audit.isEmpty)
    }

    /// A former direct room the user is invited to again has neither a name nor an avatar, and its other member
    /// is still stored: the invitation names the room, and the other member's avatar is the room's, because the
    /// members are read whenever no name or alias names the room.
    @Test func reinvitedFormerDirectRoomShowsTheOtherMembersAvatar() async throws {
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("formerDirect")
        try await fixture.join(room, state: try SummaryState.room(room, extra: [try FormerDirectRoom.bobWithAvatar(in: room)]))
        try await fixture.leave(room, [try SummaryState.member(TestMember("@me:example.org", "leave", name: "Me"), in: room)])

        try await fixture.invite(
            room,
            stripped: [
                #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#,
                #"{"type":"m.room.member","state_key":"@bob:example.org","sender":"@bob:example.org","content":{"membership":"join","displayname":"Bob"}}"#,
            ])
        let summary = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        #expect(summary?.displayName == .invitedBy(UserText("Bob")))
        #expect(summary?.avatar?.rawValue == FormerDirectRoom.bobAvatar)
        #expect(audit.isEmpty, "\(audit)")
    }
}

/// The other member of a former direct room, with an avatar.
enum FormerDirectRoom {
    static let bobAvatar = "mxc://example.org/bob"

    /// Bob's member event in `room`: joined, named and with his avatar.
    static func bobWithAvatar(in room: RoomId) throws -> Decoded<TimelineEvent> {
        try SummaryState.event(
            "m.room.member", "@bob:example.org", #"{"membership":"join","displayname":"Bob","avatar_url":"\#(bobAvatar)"}"#,
            in: room, sender: "@bob:example.org")
    }
}

/// One fixture room of the naming test.
enum NamingCase: String, CaseIterable, Sendable, CustomStringConvertible {
    /// `m.room.name` with surrounding spaces.
    case named
    /// A blank name and a canonical alias.
    case blankNameFallsToAlias
    /// Joined and invited members name the room, a left member does not.
    case heroesByUserID
    /// Seven other members: five heroes and two more.
    case heroesBeyondFive
    /// Two members share a display name: the title still names each alone (`PersonName`).
    case collidingNamesStillNamedAlone
    /// Everyone else left.
    case emptyWasFormerMembers
    /// A partial member list with the server's heroes and counts.
    case serverHeroesWhileMembersPartial
    /// An invite names its inviter.
    case invitedByInviterName
    /// Nothing but the user's own membership is known.
    case nothingKnownFallsBackToRoomID

    /// The row's name.
    var description: String { rawValue }

    /// Writes the row's room.
    func drive(_ fixture: SummaryFixture, room: RoomId) async throws {
        switch self {
        case .named:
            try await fixture.join(room, state: try SummaryState.room(room, extra: [try SummaryState.event("m.room.name", "", #"{"name":"  Party  "}"#, in: room)]))
        case .blankNameFallsToAlias:
            try await fixture.join(
                room,
                state: try SummaryState.room(
                    room,
                    extra: [
                        try SummaryState.event("m.room.name", "", #"{"name":"   "}"#, in: room),
                        try SummaryState.event("m.room.canonical_alias", "", ##"{"alias":"#party:example.org"}"##, in: room),
                    ]))
        case .heroesByUserID:
            try await fixture.join(
                room,
                state: try SummaryState.room(
                    room,
                    members: [
                        TestMember("@bob:example.org", "join", name: "Bob"), TestMember("@alice:example.org", "join", name: "Alice"),
                        TestMember("@carol:example.org", "invite", name: "Carol"), TestMember("@dave:example.org", "leave", name: "Dave"),
                    ]))
        case .heroesBeyondFive:
            try await fixture.join(
                room, state: try SummaryState.room(room, members: (1...7).map { TestMember("@u\($0):example.org", "join", name: "U\($0)") }))
        case .collidingNamesStillNamedAlone:
            try await fixture.join(
                room,
                state: try SummaryState.room(
                    room, members: [TestMember("@alice:example.org", "join", name: "Sam"), TestMember("@bob:example.org", "join", name: "Sam")]))
        case .emptyWasFormerMembers:
            try await fixture.join(
                room,
                state: try SummaryState.room(
                    room, members: [TestMember("@alice:example.org", "leave", name: "Alice"), TestMember("@bob:example.org", "ban", name: "Bob")]))
        case .serverHeroesWhileMembersPartial:
            try await fixture.state(
                room,
                try [
                    SummaryState.member(TestMember("@me:example.org", "join"), in: room),
                    SummaryState.member(TestMember("@bob:example.org", "join", name: "Bob"), in: room),
                ])
            try await fixture.setHint(room, heroes: #"["@bob:example.org","@carol:example.org","not a user"]"#, joined: 10, invited: 1)
        case .invitedByInviterName:
            try await fixture.invite(
                room,
                stripped: [
                    #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#,
                    #"{"type":"m.room.member","state_key":"@bob:example.org","sender":"@bob:example.org","content":{"membership":"join","displayname":"Bob"}}"#,
                ])
        case .nothingKnownFallsBackToRoomID:
            try await fixture.state(room, try [SummaryState.member(TestMember("@me:example.org", "join"), in: room)])
        }
    }

    /// The name the row's room must get.
    func expected(_ room: RoomId) -> RoomDisplayName {
        switch self {
        case .named: .named(UserText("Party"))
        case .blankNameFallsToAlias: Self.alias("#party:example.org")
        case .heroesByUserID: .heroes([UserText("Alice"), UserText("Bob"), UserText("Carol")], others: 0)
        case .heroesBeyondFive: .heroes((1...5).map { UserText("U\($0)") }, others: 2)
        case .collidingNamesStillNamedAlone:
            .heroes([UserText("Sam"), UserText("Sam")], others: 0)
        case .emptyWasFormerMembers: .empty(formerMembers: [UserText("Alice"), UserText("Bob")])
        case .serverHeroesWhileMembersPartial: .heroes([UserText("Bob"), UserText("@carol:example.org")], others: 8)
        case .invitedByInviterName: .invitedBy(UserText("Bob"))
        case .nothingKnownFallsBackToRoomID: .roomId(room)
        }
    }

    /// A room alias known to be valid.
    private static func alias(_ text: String) -> RoomDisplayName {
        guard let alias = try? RoomAlias(text) else {
            preconditionFailure("test aliases are valid")
        }
        return .alias(alias)
    }
}
