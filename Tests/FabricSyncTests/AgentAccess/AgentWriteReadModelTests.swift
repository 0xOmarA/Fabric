import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// The read models agent access's writing tools read (agent access 4.10, 15.6, 15.8, 15.13, 15.14), each over a store
/// built by the send harness: which direct chat a message to a person goes to, with the grant's room filter applied
/// inside the read (a chat the grant hides is `hidden`, never named); whom the user ignores; whether every joined room
/// already shows a display name; whether a room's name already is a name, read from that room alone; and which of the
/// IDs a message writes are members of the room, read one by one.
@Suite(.scratchDirectory)
struct AgentWriteReadModelTests {
    /// bob.
    static let bob = try! UserId("@bob:example.org")
    /// carol.
    static let carol = try! UserId("@carol:example.org")

    /// alice's one direct chat with bob is encrypted: a grant that shows every room gets it as the joined chat, one that
    /// leaves encrypted conversations out gets `hidden` (so the tool refuses instead of creating a second chat), and a
    /// person with no chat gets `none` under either.
    @Test func directChatChoicesHideAnEncryptedChatFromAGrantThatExcludesThem() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let chat = try RoomId("!encrypted-dm:example.org")
        try await harness.join(chat, state: try Self.directChat(chat, with: Self.bob, encrypted: true))
        try await harness.setDirect(chat, user: Self.bob)

        // Act
        let shown = try await DirectChatChoices(scope: Self.scope(harness, .everyRoom)).choice(with: Self.bob)
        let hidden = try await DirectChatChoices(scope: Self.scope(harness, .unencryptedOnly)).choice(with: Self.bob)
        let nobody = try await DirectChatChoices(scope: Self.scope(harness, .unencryptedOnly)).choice(with: Self.carol)

        // Assert
        #expect(shown == .joined(chat))
        #expect(hidden == .hidden)
        #expect(nobody == DirectChatChoice.none)
    }

    /// An unencrypted direct chat with bob stays the joined chat under a grant that leaves encrypted conversations out.
    @Test func directChatChoicesKeepAnUnencryptedChatUnderAnyGrant() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let chat = try RoomId("!plain-dm:example.org")
        try await harness.join(chat, state: try Self.directChat(chat, with: Self.bob, encrypted: false))
        try await harness.setDirect(chat, user: Self.bob)

        // Act
        let choice = try await DirectChatChoices(scope: Self.scope(harness, .unencryptedOnly)).choice(with: Self.bob)

        // Assert
        #expect(choice == .joined(chat))
    }

    /// bob's pending direct invitation, whose stripped state names only the user's own invite, is the chat to accept
    /// for a message to bob, and none for carol; once the grant leaves encrypted conversations out, an invitation whose
    /// stripped state shows encryption is `hidden`.
    @Test func directChatChoicesPickAPendingDirectInvitationFromThePerson() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let plain = try RoomId("!invited-dm:example.org")
        let invite = #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite","is_direct":true}}"#
        try await harness.invite(plain, stripped: [invite])

        // Act
        let toBob = try await DirectChatChoices(scope: Self.scope(harness, .unencryptedOnly)).choice(with: Self.bob)
        let toCarol = try await DirectChatChoices(scope: Self.scope(harness, .unencryptedOnly)).choice(with: Self.carol)
        try await harness.invite(plain, stripped: [invite, #"{"type":"m.room.encryption","state_key":"","sender":"@bob:example.org","content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#])
        let hidden = try await DirectChatChoices(scope: Self.scope(harness, .unencryptedOnly)).choice(with: Self.bob)

        // Assert
        #expect(toBob == .invited(plain))
        #expect(toCarol == DirectChatChoice.none)
        #expect(hidden == .hidden)
    }

    /// The ignore list answers for the person on it and no one else.
    @Test func ignoredPeopleNameOnlyThePersonTheUserIgnores() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await IgnoredUserRows.ignore(Self.carol, writer: harness.writer)
        let people = IgnoredPeople(scope: Self.scope(harness, .everyRoom))

        // Act
        let carol = try await people.ignores(Self.carol)
        let bob = try await people.ignores(Self.bob)

        // Assert
        #expect(carol)
        #expect(!bob)
    }

    /// The user is "Myself" in the harness's room: that name is shown everywhere, another is not; once a second joined
    /// room shows another name for the user, "Myself" no longer holds everywhere.
    @Test func ownDisplayNamesHoldOnlyWhenEveryJoinedRoomShowsTheName() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let names = OwnDisplayNames(scope: Self.scope(harness, .everyRoom))
        let elsewhere = try RoomId("!elsewhere:example.org")

        // Act
        let everywhere = try await names.everyJoinedRoomShows(UserText("Myself"))
        let other = try await names.everyJoinedRoomShows(UserText("Someone Else"))
        try await harness.join(
            elsewhere,
            state: [
                try RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-elsewhere", in: elsewhere),
                try RoomEvents.state("m.room.member", SendHarness.me.rawValue, #"{"membership":"join","displayname":"Elsewhere"}"#, id: "$me-elsewhere", in: elsewhere),
            ])
        let afterSecondRoom = try await names.everyJoinedRoomShows(UserText("Myself"))

        // Assert
        #expect(everywhere)
        #expect(!other)
        #expect(!afterSecondRoom)
    }

    /// The user is "Myself" in the harness's room and "Elsewhere" in an encrypted room: a grant that shows every room
    /// finds the name not shown everywhere, and one that leaves encrypted conversations out reads only the room it
    /// shows, so the hidden room's name never decides its answer.
    @Test func ownDisplayNamesLeaveOutTheRoomsTheGrantHides() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let hidden = try RoomId("!hidden:example.org")
        try await harness.join(
            hidden,
            state: [
                try RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-hidden", in: hidden),
                try RoomEvents.state("m.room.member", SendHarness.me.rawValue, #"{"membership":"join","displayname":"Elsewhere"}"#, id: "$me-hidden", in: hidden),
                try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-hidden", in: hidden),
            ])

        // Act
        let everyRoom = try await OwnDisplayNames(scope: Self.scope(harness, .everyRoom)).everyJoinedRoomShows(UserText("Myself"))
        let shownRooms = try await OwnDisplayNames(scope: Self.scope(harness, .unencryptedOnly)).everyJoinedRoomShows(UserText("Myself"))

        // Assert
        #expect(!everyRoom)
        #expect(shownRooms)
    }

    /// Two rooms named "Design" and "Ops": each room's settings say its own name holds and the other room's does not.
    @Test func roomSettingsStatesReadTheNameOfTheirOwnRoomOnly() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let design = try RoomId("!design:example.org")
        let ops = try RoomId("!ops:example.org")
        for (room, name) in [(design, "Design"), (ops, "Ops")] {
            try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [
                try RoomEvents.state("m.room.name", "", #"{"name":"\#(name)"}"#, id: "$name-\(name)", in: room)
            ])
        }
        let scope = Self.scope(harness, .everyRoom)

        // Act
        let designIsDesign = try await RoomSettingsStates(scope: scope, room: VisibleRoom(resolvedByGrant: design)).nameIs(UserText("Design"))
        let designIsOps = try await RoomSettingsStates(scope: scope, room: VisibleRoom(resolvedByGrant: design)).nameIs(UserText("Ops"))
        let opsIsOps = try await RoomSettingsStates(scope: scope, room: VisibleRoom(resolvedByGrant: ops)).nameIs(UserText("Ops"))

        // Assert
        #expect(designIsDesign)
        #expect(!designIsOps)
        #expect(opsIsOps)
    }

    /// Among the IDs a message writes, the room's joined and invited members are present; one who left, a stranger and a
    /// member of another room are not.
    @Test func presentMembersAreTheJoinedAndInvitedAmongTheWrittenIDs() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let room = try RoomId("!members:example.org")
        let dave = try UserId("@dave:example.org")
        let erin = try UserId("@erin:example.org")
        let stranger = try UserId("@stranger:example.org")
        try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [
            try RoomEvents.state("m.room.member", Self.bob.rawValue, #"{"membership":"join"}"#, id: "$bob-members", in: room),
            try RoomEvents.state("m.room.member", Self.carol.rawValue, #"{"membership":"invite"}"#, id: "$carol-members", in: room),
            try RoomEvents.state("m.room.member", dave.rawValue, #"{"membership":"leave"}"#, id: "$dave-members", in: room),
        ])
        let other = try RoomId("!other:example.org")
        try await harness.join(other, state: try UnreadFixture.baseState(of: other) + [
            try RoomEvents.state("m.room.member", erin.rawValue, #"{"membership":"join"}"#, id: "$erin-other", in: other)
        ])
        let facts = RoomFactsRepository(scope: Self.scope(harness, .everyRoom), room: VisibleRoom(resolvedByGrant: room))

        // Act
        let present = try await facts.presentMembers(among: [Self.bob, Self.carol, dave, erin, stranger])

        // Assert
        #expect(present == [Self.bob, Self.carol])
    }

    /// The people the user shares a conversation with, under a grant (agent access 4.10, 15.7): bob is only in an
    /// encrypted room, carol in that one and an unencrypted one. A grant that shows every room keeps both; one that
    /// leaves encrypted conversations out keeps carol (through the visible room) and not bob, so people search never
    /// lists bob as a contact from what the store holds; a stranger the store holds in no room is no contact under either
    /// grant. Mistakes caught: the shared rooms not filtered by the grant (bob a contact through a hidden room), every
    /// person asked counted under a grant that hides nothing (a typed stranger on another server then passed the Read
    /// Only reach and was looked up there, the leak `OtherServerReachTests` found).
    @Test func sharedPeopleAreThoseInAConversationTheGrantShows() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let hidden = try RoomId("!hidden-shared:example.org")
        let visible = try RoomId("!visible-shared:example.org")
        try await harness.join(hidden, state: try Self.room(hidden, tag: "hidden", members: [Self.bob, Self.carol], encrypted: true))
        try await harness.join(visible, state: try Self.room(visible, tag: "visible", members: [Self.carol], encrypted: false))

        // Act
        let stranger = try UserId("@stranger:elsewhere.example")
        let every = try await SharedPeople(scope: Self.scope(harness, .everyRoom)).sharing([Self.bob, Self.carol, stranger])
        let limited = try await SharedPeople(scope: Self.scope(harness, .unencryptedOnly)).sharing([Self.bob, Self.carol, stranger])

        // Assert
        #expect(every == [Self.bob, Self.carol])
        #expect(limited == [Self.carol])
    }

    /// A complete snapshot of a room of the user and `members`, encrypted when `encrypted` says so; `tag` keeps its
    /// event IDs apart from other rooms'.
    static func room(_ room: RoomId, tag: String, members: [UserId], encrypted: Bool) throws -> [Decoded<TimelineEvent>] {
        let me = SendHarness.me.rawValue
        var events = [try RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-\(tag)", sender: me, in: room)]
        events.append(try RoomEvents.state("m.room.member", me, #"{"membership":"join"}"#, id: "$me-\(tag)", sender: me, in: room))
        for (index, member) in members.enumerated() {
            events.append(
                try RoomEvents.state("m.room.member", member.rawValue, #"{"membership":"join"}"#, id: "$member\(index)-\(tag)", sender: member.rawValue, in: room))
        }
        if encrypted {
            events.append(try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-\(tag)", sender: me, in: room))
        }
        return events
    }

    /// The read scope over `harness`'s readers with `rooms` as the grant's room filter.
    static func scope(_ harness: SendHarness, _ rooms: GrantRoomFilter) -> AccountReadScope {
        AccountReadScope(account: harness.schema.store.account, readers: harness.readers, migrations: .empty, rooms: rooms)
    }

    /// A complete snapshot of a direct chat of the user and `user` alone, encrypted when `encrypted` says so.
    static func directChat(_ room: RoomId, with user: UserId, encrypted: Bool) throws -> [Decoded<TimelineEvent>] {
        let encryption = try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-dm", sender: user.rawValue, in: room)
        return try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-dm", sender: user.rawValue, in: room),
            RoomEvents.state("m.room.member", user.rawValue, #"{"membership":"join"}"#, id: "$peer-dm", sender: user.rawValue, in: room),
            RoomEvents.state("m.room.member", SendHarness.me.rawValue, #"{"membership":"join"}"#, id: "$me-dm", sender: SendHarness.me.rawValue, in: room),
        ] + (encrypted ? [encryption] : [])
    }
}
