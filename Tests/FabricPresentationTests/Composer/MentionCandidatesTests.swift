import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The members the composer's `@` completion offers, read from the store (R027; `mentions.md` 57 to 77; ES 1.8.6 rule
/// 4): a member matches by its room name or user ID, by prefix or word start, without case or diacritics, never by its
/// server name alone and never the account's own user; recent speakers come first, then the rest by name, at most the
/// limit, each under its disambiguated room name.
@Suite(.scratchDirectory)
struct MentionCandidatesTests {
    /// The room.
    static let room = try! RoomId("!mentions:example.org")
    /// The first message's time.
    static let start: Int64 = 1_700_006_400_000

    /// The member event of `user` named `name`, as extra join state.
    static func member(_ user: String, named name: String, membership: String = "join") -> String {
        #"{"event_id":"$member-\#(user.dropFirst().prefix { $0 != ":" })","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1700000000000,"content":{"membership":"\#(membership)","displayname":"\#(name)"}}"#
    }

    /// The names of the members of the room matching `text`.
    static func names(matching text: String, in store: PresentationStore, limit: Int = MentionCandidates.limit) async -> [String] {
        await MentionCandidates(readers: store.readers, own: PresentationStore.me).members(of: room, matching: text, limit: limit).map(\.name)
    }

    /// "al" finds Alice and Alfred by name, Zed.Ali and Zoë Ålund by a word (without the ring), not Kim, whose server is
    /// alpha.org; "ALU" finds Zoë Ålund alone, without case or diacritics; "kim:al" finds Kim by her user ID; "me" finds
    /// nobody, since the account's own user is never offered.
    @Test func membersMatchByNameOrUserIdWithoutCaseOrDiacriticsButNeverByServerOrSelf() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(
            Self.room, name: "Mentions",
            members: [PresentationStore.alice, try UserId("@alfred:example.org"), try UserId("@zed.ali:example.org"), PresentationStore.bob],
            state: [Self.member("@zoe:example.org", named: "Zoë Ålund"), Self.member("@kim:alpha.org", named: "Kim")])

        // Act
        let al = await Self.names(matching: "al", in: store)
        let alu = await Self.names(matching: "ALU", in: store)
        let kim = await Self.names(matching: "kim:al", in: store)
        let me = await Self.names(matching: "me", in: store)
        await store.release()

        // Assert
        #expect(al == ["Alfred", "Alice", "Zed.Ali", "Zoë Ålund"])
        #expect(alu == ["Zoë Ålund"])
        #expect(kim == ["Kim"])
        #expect(me.isEmpty)
    }

    /// An invitation can be mentioned before the person accepts. A departed member is no longer a room suggestion.
    @Test func invitationsAreImmediatelyEligibleForRoomCompletion() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Review", state: [
            Self.member("@pending:example.org", named: "Reviewer Pending", membership: "invite"),
            Self.member("@former:example.org", named: "Reviewer Former", membership: "leave"),
        ])

        // Act
        let matching = await Self.names(matching: "reviewer", in: store)
        await store.release()

        // Assert
        #expect(matching == ["Reviewer Pending"])
    }

    /// Of sixty members, the two who spoke come first, the newest speaker before the older, then the rest by name,
    /// and the completion stops at the limit.
    @Test func recentSpeakersComeFirstThenNamesUpToTheLimit() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let members = try (0..<60).map { try UserId("@m\($0 < 10 ? "0" : "")\($0):example.org") }
        try await store.join(Self.room, name: "Crowd", members: members)
        try await store.sync([
            TestMessage("$older", in: Self.room, from: members[42], body: "hi", at: Self.start),
            TestMessage("$newer", in: Self.room, from: members[7], body: "hello", at: Self.start + 1),
        ])

        // Act
        let names = await Self.names(matching: "m", in: store)
        await store.release()

        // Assert
        #expect(names.count == MentionCandidates.limit)
        #expect(Array(names.prefix(4)) == ["M07", "M42", "M00", "M01"])
    }

    /// Two members who share a display name are both offered, each under the name alone, which the pill shows
    /// (`PersonName`, lead 2026-11-23); the candidate's user ID says which one it mentions.
    @Test func membersSharingADisplayNameAreOfferedUnderTheNameAlone() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Twins", members: [PresentationStore.alice, try UserId("@alice:other.org")])

        // Act
        let names = await Self.names(matching: "ali", in: store)
        await store.release()

        // Assert
        #expect(names == ["Alice", "Alice"])
    }
}
