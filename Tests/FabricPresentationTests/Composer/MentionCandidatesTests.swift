import FabricCore
@testable import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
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

    /// The ASCII path and the Unicode path agree about word starts, delimiters and full-name prefixes.
    @Test func wordMatchingKeepsTheUnicodePrefixAndWordRules() {
        // Arrange
        let names = ["Anna Lee", "Joe.Zed-42", "St.John Smith-Jones", "@jane_doe", "  Ana", "Łukasz Żak", "Zoë Ålund", "فاطمة حسن", "上海 • 设计"]
        let queries = ["", "a", "JOE.z", "ze", "Lee", "mith", "smith-j", "42", "@j", "doe", "ALU", "ZAK", "حس", "设计"]

        // Act
        let mismatches = names.flatMap { name in
            let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return queries.filter { query in
                let needle = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                let match = folded.hasPrefix(needle) || folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(needle) }
                return MentionCandidates.fold(name) != folded || MentionCandidates.matches(needle, in: name) != match
            }
        }

        // Assert
        #expect(mismatches.isEmpty)
    }

    /// Reading the writer's own name for the first row should not decode everyone else a second time.
    @Test func readingTheWriterDoesNotScanTheRoom() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let small = try RoomId("!few:example.org")
        let members = try (0..<240).map { try UserId("@guest\($0):example.org") }
        try await store.join(small, name: "Small", members: [PresentationStore.alice])
        try await store.join(Self.room, name: "Crowd", members: members)

        // Act
        let result = try await store.readers.read { snapshot throws(StoreFailure) in
            let start = snapshot.statementSteps
            let first = try MentionCandidates.ownMember(of: small, matching: "me", own: PresentationStore.me, in: snapshot)
            let next = snapshot.statementSteps
            let second = try MentionCandidates.ownMember(of: Self.room, matching: "me", own: PresentationStore.me, in: snapshot)
            return (first, second, next - start, snapshot.statementSteps - next)
        }.value
        await store.release()

        // Assert
        #expect(result.0?.user == PresentationStore.me)
        #expect(result.0 == result.1)
        #expect(result.3 <= result.2 + 10)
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

    /// The results limit applies before reading access rules and choosing servers from each room's members.
    @Test func roomLinksOnlyReadRoutingForTheVisibleResults() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let first = try RoomId("!first:example.org")
        let members = try (0..<180).map { try UserId("@guest\($0):example.org") }
        try await store.join(first, name: "Art", members: [PresentationStore.alice])
        try await store.join(Self.room, name: "Zine", members: members)

        // Act
        let result = try await store.readers.read { snapshot throws(StoreFailure) in
            let start = snapshot.statementSteps
            let narrow = try MentionCandidates.rooms(matching: "ar", limit: 1, own: PresentationStore.me, in: snapshot)
            let next = snapshot.statementSteps
            let broad = try MentionCandidates.rooms(matching: "", limit: 1, own: PresentationStore.me, in: snapshot)
            return (narrow, broad, next - start, snapshot.statementSteps - next)
        }.value
        await store.release()

        // Assert
        #expect(result.0.first?.room == first)
        #expect(result.1 == result.0)
        #expect(result.3 <= result.2 + 10)
    }

    /// `#` offers every joined room that has a name, aliased or not, but never a direct conversation or a space: "pl"
    /// finds Planning, which has no alias and links by its ID through its servers, and Plaza by its alias, which it links
    /// by; the direct room named Plato and the space named Plans are left out.
    @Test func roomsWithoutAnAliasAreOfferedByNameAndDirectRoomsAndSpacesAreNot() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let planning = try RoomId("!planning:example.org")
        let plaza = try RoomId("!plaza:example.org")
        let plato = try RoomId("!plato:example.org")
        let alias = try RoomAlias("#plaza:example.org")
        try await store.join(planning, name: "Planning", members: [PresentationStore.alice], state: [
            #"{"event_id":"$planning-rules","type":"m.room.join_rules","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"join_rule":"invite"}}"#,
        ])
        try await store.join(plaza, name: "Plaza", state: [
            ##"{"event_id":"$plaza-alias","type":"m.room.canonical_alias","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"alias":"#plaza:example.org"}}"##,
            #"{"event_id":"$plaza-rules","type":"m.room.join_rules","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"join_rule":"public"}}"#,
        ])
        try await store.join(plato, name: "Plato", members: [PresentationStore.bob])
        try await store.join(try RoomId("!plans:example.org"), name: "Plans", state: [
            #"{"event_id":"$plans-space","type":"m.room.create","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000001,"content":{"room_version":"11","type":"m.space"}}"#,
        ])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@bob:example.org":["!plato:example.org"]}"#)

        // Act
        let rooms = await MentionCandidates(readers: store.readers, own: PresentationStore.me).rooms(matching: "pl", limit: 10)
        await store.release()

        // Assert
        #expect(rooms.map(\.name) == ["Planning", "Plaza"])
        #expect(rooms.first?.alias == nil)
        #expect(rooms.first?.access == .closed)
        #expect(rooms.first?.via.isEmpty == false)
        #expect(rooms.last?.alias == alias)
        #expect(rooms.last?.access == .open)
        #expect(rooms.last?.via.isEmpty == true)
    }

    /// A typed `#name` finds only the rooms named exactly that, each linked by its canonical alias when it has one.
    @Test func roomsNamedExactlyAreFoundForTypedNames() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(try RoomId("!plaza:example.org"), name: "plaza", state: [
            ##"{"event_id":"$plaza-alias","type":"m.room.canonical_alias","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"alias":"#plaza:example.org"}}"##,
        ])
        try await store.join(try RoomId("!plaza-two:example.org"), name: "plaza-two")

        // Act
        let rooms = await MentionCandidates(readers: store.readers, own: PresentationStore.me).rooms(named: ["plaza", "plaz", "Plaza"])
        await store.release()

        // Assert
        #expect(rooms.map(\.name) == ["plaza"])
        #expect(rooms.first?.alias == (try RoomAlias("#plaza:example.org")))
    }

    /// The account's own member is found by its name for the list's first row, though `members` never offers it.
    @Test func theOwnMemberIsFoundByName() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Own", members: [PresentationStore.alice])
        let candidates = MentionCandidates(readers: store.readers, own: PresentationStore.me)

        // Act
        let me = await candidates.ownMember(of: Self.room, matching: "m")
        let none = await candidates.ownMember(of: Self.room, matching: "ali")
        await store.release()

        // Assert
        #expect(me?.user == PresentationStore.me)
        #expect(me?.name == "Me")
        #expect(none == nil)
    }
}
