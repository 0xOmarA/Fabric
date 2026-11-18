import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch

/// The people and conversations a query names, resolved over the account's directories (spec Q10, Q11; DC 14.6), and
/// the lists the search window offers from them in R12's order.
@Suite(.serialized, .scratchDirectory)
struct DirectoryValueResolverTests {
    /// Q10: `me` is the account; a user ID the person this store knows by it, an unknown one that user by local part,
    /// and nobody for a malformed one; `@local` every known person of that local part on any server (two "ava"s are ambiguous, listed in R12's
    /// order); a display name only people of exactly that name, folded. Mistakes caught: a name matched by its
    /// beginning ("Ben" taken as "Ben Ortiz"), a local part matched on one server only, a malformed user ID taken as
    /// found.
    @Test func peopleResolveByMeUserIdLocalPartAndExactName() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver()

        // Act
        let me = await resolver.resolve(person: .me)
        let ben = await resolver.resolve(person: .userID("@ben:fabric.test"))
        let stranger = await resolver.resolve(person: .userID("@zed:far.test"))
        let malformed = await resolver.resolve(person: .userID("nobody"))
        let benByLocal = await resolver.resolve(person: .localpart("ben"))
        let avas = await resolver.resolve(person: .localpart("ava"))
        let avaChen = await resolver.resolve(person: .name("AVA CHEN"))
        let benOrtiz = await resolver.resolve(person: .name("Ben Ortiz"))
        let benOnly = await resolver.resolve(person: .name("Ben"))
        await fixture.store.close()

        // Assert
        #expect(me == .person(ResolvedPerson(userID: SearchStore.alice, displayName: "Alice")))
        #expect(ben == .person(Fixture.benPerson))
        #expect(stranger == .person(ResolvedPerson(userID: TestIDs.user("@zed:far.test"), displayName: "zed")))
        #expect(malformed == .notFound)
        #expect(benByLocal == .person(Fixture.benPerson))
        #expect(avas == .ambiguous([Fixture.avaOne, Fixture.avaTwo]))
        #expect(avaChen == .ambiguous([Fixture.avaOne, Fixture.avaTwo]))
        #expect(benOrtiz == .person(Fixture.benPerson))
        #expect(benOnly == .notFound)
    }

    /// Q11: a full address names its room and `#local` every room with that local part (two "#general"s are
    /// ambiguous); a room ID resolves for a room the account left; `@ben` names the direct conversation with Ben; a
    /// name exactly, two "General"s ambiguous; a space's name its joined conversations. Mistakes caught: an address
    /// matched by its beginning (`#design` taken as `#design-review`), a space answered as itself, a left room lost.
    @Test func conversationsResolveByAddressRoomIdPersonNameAndSpace() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver()

        // Act
        let review = await resolver.resolve(conversation: .alias("#design-review:fabric.test"))
        let design = await resolver.resolve(conversation: .alias("#design"))
        let generals = await resolver.resolve(conversation: .alias("#general"))
        let left = await resolver.resolve(conversation: .roomID(Fixture.left.rawValue))
        let unknown = await resolver.resolve(conversation: .roomID("!nowhere:fabric.test"))
        let withBen = await resolver.resolve(conversation: .direct(.localpart("ben")))
        let withAva = await resolver.resolve(conversation: .direct(.userID("@ava:one.test")))
        let byName = await resolver.resolve(conversation: .name("general"))
        let space = await resolver.resolve(conversation: .name("Engineering"))
        await fixture.store.close()

        // Assert
        #expect(review == .conversations([ResolvedConversation(roomID: Fixture.review, name: "Design Review")]))
        #expect(design == .conversations([ResolvedConversation(roomID: Fixture.design, name: "Design")]))
        #expect(generals == .ambiguous(Fixture.bothGenerals))
        #expect(left == .conversations([ResolvedConversation(roomID: Fixture.left, name: Fixture.left.rawValue)]))
        #expect(unknown == .notFound)
        #expect(withBen == .conversations([ResolvedConversation(roomID: Fixture.direct, name: "Ben Ortiz")]))
        #expect(withAva == .notFound)
        #expect(byName == .ambiguous(Fixture.bothGenerals))
        #expect(space == .conversations([ResolvedConversation(roomID: Fixture.review, name: "Design Review"), Fixture.general]))
    }

    /// A caller limited to some conversations (a connected program) is never answered, offered or given as a
    /// candidate a conversation outside them: "General" names the visible one alone, "#design" and the space it may not
    /// see are not found, and the In lists leave them out; with a third "General" it may not see, the two it may are the
    /// candidates and the third is not. Mistake caught: visibility applied to answers but not to candidates or lists
    /// (the hidden "General" listed as a candidate).
    @Test func aCallerNeverSeesAConversationOutsideItsAccess() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver(visibility: .only([Fixture.generalHere, Fixture.direct]))

        // Act
        let general = await resolver.resolve(conversation: .name("General"))
        let design = await resolver.resolve(conversation: .alias("#design"))
        let space = await resolver.resolve(conversation: .name("Engineering"))
        let listed = try await resolver.conversations(beginning: "", limit: 10).map(\.roomID)
        let typed = try await resolver.conversations(beginning: "g", limit: 10).map(\.roomID)
        await fixture.store.close()
        let crowded = try await Fixture.make(hiddenGeneral: true)
        let generals = await crowded.resolver(visibility: .only([Fixture.generalHere, Fixture.generalThere])).resolve(conversation: .name("General"))
        await crowded.store.close()

        // Assert
        #expect(general == .conversations([Fixture.general]))
        #expect(design == .notFound)
        #expect(space == .notFound)
        #expect(Set(listed) == [Fixture.generalHere, Fixture.direct])
        #expect(typed == [Fixture.generalHere])
        #expect(generals == .ambiguous(Fixture.bothGenerals))
    }

    /// The program path (`search_messages`' `understood`): a query parsed by the query language and resolved over the
    /// real directories, for a caller limited to three conversations, echoes `#design-review:fabric.test` resolved to
    /// its room; `@ava` unresolved as `ambiguous` with both Avas ranked; `#design`, which the caller may not see, as
    /// `not_found` with no candidate; `before:someday` as `unreadable`; and "General" resolved to the one visible room.
    /// Mistakes caught: a hidden conversation offered as a candidate, candidates out of R12's order, an address taken
    /// as a name.
    @Test func programsGetStableReasonsAndOnlyVisibleCandidates() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver(visibility: .only([Fixture.review, Fixture.generalHere, Fixture.direct]))
        let query = try LanguageFixture.parse("deploy in:#design-review:fabric.test from:@ava in:#design before:someday in:General")

        // Act
        let echo = await query.resolved(by: resolver).echo
        await fixture.store.close()

        // Assert
        #expect(echo.filters.map(\.modifier) == ["in", "in"])
        #expect(echo.filters.map { $0.resolvedTo.map(\.id) } == [[Fixture.review.rawValue], [Fixture.generalHere.rawValue]])
        #expect(echo.unresolved.map(\.reason) == ["ambiguous", "not_found", "unreadable"])
        #expect(echo.unresolved.map(\.modifier) == ["from", "in", "before"])
        #expect(echo.unresolved[0].candidates.map(\.id) == ["@ava:one.test", "@ava:two.test"])
        #expect(echo.unresolved[1].candidates.isEmpty)
    }

    /// A directory that cannot be read (a damaged first leaf of `people_word` and `room_directory_word`) answers
    /// `lookupFailed` for a person and a conversation, never `notFound`, reports the damage so the directories are
    /// rebuilt, and the echo for programs gives the reason `lookup_failed`. Mistake caught: a failed read answered as
    /// `notFound` (a program telling the person there is no such conversation when it could not look).
    @Test func aFailedLookupIsNeverToldAsNotFound() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let root = fixture.store.root
        await fixture.store.close()
        try await StoreSurgery.corruptFirstLeafHeader(root: root, of: .peopleWord)
        try await StoreSurgery.corruptFirstLeafHeader(root: root, of: .roomWord)
        let store = try await SearchStore.open(root: root)
        let damage = RecordingDamage()
        let resolver = DirectoryValueResolver(
            readers: store.readers, account: SearchStore.alice, damage: damage, use: NoSearchUse(), visibility: .everyConversation,
            now: { Fixture.now })
        let query = try LanguageFixture.parse(#"deploy from:"Ava Chen" in:General"#)

        // Act
        let person = await resolver.resolve(person: .name("Ava Chen"))
        let conversation = await resolver.resolve(conversation: .name("General"))
        let echo = await query.resolved(by: resolver).echo
        await store.close()

        // Assert
        #expect(person == .lookupFailed)
        #expect(conversation == .lookupFailed)
        #expect(echo.unresolved.map(\.reason) == ["lookup_failed", "lookup_failed"])
        #expect(damage.targets.contains(.directories))
    }

    /// People follow the caller's access as `search_people` follows a grant (agent access 4.10, 15.7): Ben is only in a
    /// direct conversation the caller may not see, so by name and by local part he is not found and the From list
    /// leaves him out; his full user ID still resolves (it was typed) but only to "ben", never his display name, exactly
    /// as an unknown ID would; `in:@ben` is not found, by local part or by full ID. With nothing hidden he resolves by
    /// name as before. Mistakes caught: people offered over every conversation whatever the access (Ben a candidate
    /// through a hidden room), a hidden person's display name given for a typed ID, the hidden direct conversation
    /// answered through `@person`.
    @Test func peopleUnderAnAccessAreOnlyThoseInConversationsItSees() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver(visibility: .only([Fixture.generalHere]))
        let ben = TestIDs.user("@ben:fabric.test")

        // Act
        let byName = await resolver.resolve(person: .name("Ben Ortiz"))
        let byLocal = await resolver.resolve(person: .localpart("ben"))
        let byID = await resolver.resolve(person: .userID(ben.rawValue))
        let listed = try await resolver.people(beginning: "be", limit: 10).map(\.userID)
        let popover = try await resolver.people(beginning: "", limit: 50).map(\.userID)
        let direct = await resolver.resolve(conversation: .direct(.localpart("ben")))
        let directByID = await resolver.resolve(conversation: .direct(.userID(ben.rawValue)))
        let open = await fixture.resolver().resolve(person: .name("Ben Ortiz"))
        await fixture.store.close()

        // Assert
        #expect(byName == .notFound)
        #expect(byLocal == .notFound)
        #expect(byID == .person(ResolvedPerson(userID: ben, displayName: "ben")))
        #expect(!listed.contains(ben))
        #expect(listed.contains(TestIDs.user("@bea:fabric.test")))
        #expect(!popover.contains(ben))
        #expect(direct == .notFound)
        #expect(directByID == .notFound)
        #expect(open == .person(ResolvedPerson(userID: ben, displayName: "Ben Ortiz")))
    }

    /// R12: after `from:` "av" offers the two "Ava Chen"s (their names begin with it) before "Beatrice Avalos" (a later
    /// word does), and the one opened an hour ago first among the Avas; after `in:` "re" offers "Release Train" before
    /// "Design Review" even when only "Design Review" was opened; an empty In popover offers the most used conversation
    /// first, then the rest alphabetically.
    /// Mistakes caught: use ranked above the beginning of the name, alphabetical order alone, the popover ignoring use.
    @Test func listsFollowNameBeginningThenUseThenAlphabet() async throws {
        // Arrange
        let fixture = try await Fixture.make()
        let hourAgo = Fixture.now.addingTimeInterval(-3_600)
        let plain = fixture.resolver()
        let used = fixture.resolver(
            use: FixedUse(people: [TestIDs.user("@ava:two.test"): [hourAgo]], rooms: [Fixture.review: [hourAgo]], mostUsedRooms: [Fixture.generalThere]))

        // Act
        let people = try await plain.people(beginning: "av", limit: 10).map(\.userID)
        let peopleUsed = try await used.people(beginning: "av", limit: 10).map(\.userID)
        let rooms = try await used.conversations(beginning: "re", limit: 10).map(\.roomID)
        let popover = try await used.conversations(beginning: "", limit: 3).map(\.roomID)
        await fixture.store.close()

        // Assert
        let avaOne = TestIDs.user("@ava:one.test")
        let avaTwo = TestIDs.user("@ava:two.test")
        let bea = TestIDs.user("@bea:fabric.test")
        #expect(people == [avaOne, avaTwo, bea])
        #expect(peopleUsed == [avaTwo, avaOne, bea])
        #expect(rooms == [Fixture.release, Fixture.review])
        #expect(popover == [Fixture.generalThere, Fixture.direct, Fixture.design])
    }

    /// Slack's frecency weights (R12): 100 within four hours, 80 a day, 60 three days, 40 a week, 20 thirty days, 10
    /// ninety days, 0 older; only the ten newest openings count. Mistake caught: a weight band off by one step, every
    /// opening counted.
    @Test func frecencyWeighsTheLastTenOpeningsByAge() {
        // Arrange
        let now = Fixture.now
        let hour: TimeInterval = 3_600
        let ages: [TimeInterval] = [1, 5 * hour, 25 * hour, 4 * 24 * hour, 8 * 24 * hour, 31 * 24 * hour, 91 * 24 * hour]
        let eleven = Array(repeating: now, count: 11)

        // Act
        let weights = ages.map { SearchFrecency.score(of: [now.addingTimeInterval(-$0)], now: now) }
        let capped = SearchFrecency.score(of: eleven, now: now)

        // Assert
        #expect(weights == [100, 80, 60, 40, 20, 10, 0])
        #expect(capped == 1_000)
    }
}

/// A use history a test sets.
struct FixedUse: SearchUseHistory {
    /// People's openings.
    var people: [UserId: [Date]] = [:]
    /// Conversations' openings.
    var rooms: [RoomId: [Date]] = [:]
    /// The most used conversations.
    var mostUsedRooms: [RoomId] = []

    /// The openings of `rooms` this history holds.
    func openings(ofConversations rooms: [RoomId]) async -> [RoomId: [Date]] {
        self.rooms.filter { rooms.contains($0.key) }
    }

    /// The openings of `people` this history holds.
    func openings(ofPeople people: [UserId]) async -> [UserId: [Date]] {
        self.people.filter { people.contains($0.key) }
    }

    /// The most used conversations.
    func mostUsedConversations(limit: Int, now: Date) async -> [RoomId] {
        Array(mostUsedRooms.prefix(limit))
    }

    /// Nobody.
    func mostUsedPeople(limit: Int, now: Date) async -> [UserId] {
        []
    }
}

/// An account (Alice) with people on three servers and conversations named alike.
private struct Fixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let review = TestIDs.room("review")
    static let design = TestIDs.room("design")
    static let generalHere = TestIDs.room("generalHere")
    static let generalThere = TestIDs.room("generalThere")
    static let release = TestIDs.room("release")
    static let direct = TestIDs.room("direct")
    static let space = TestIDs.room("engineering")
    static let left = TestIDs.room("left")
    static let generalHidden = TestIDs.room("generalHidden")
    static let benPerson = ResolvedPerson(userID: TestIDs.user("@ben:fabric.test"), displayName: "Ben Ortiz")
    static let avaOne = ResolvedPerson(userID: TestIDs.user("@ava:one.test"), displayName: "Ava Chen")
    static let avaTwo = ResolvedPerson(userID: TestIDs.user("@ava:two.test"), displayName: "Ava Chen")
    static let general = ResolvedConversation(roomID: generalHere, name: "General")
    static let bothGenerals = [general, ResolvedConversation(roomID: generalThere, name: "General")]

    /// The store.
    let store: SearchStore

    /// The resolver over the store for Alice, at `now`.
    func resolver(use: any SearchUseHistory = NoSearchUse(), visibility: ConversationVisibility = .everyConversation) -> DirectoryValueResolver {
        DirectoryValueResolver(
            readers: store.readers, account: SearchStore.alice, damage: RecordingDamage(), use: use, visibility: visibility, now: { Fixture.now })
    }

    /// The account's rooms and people, the directories drained; with `hiddenGeneral`, a third "General".
    static func make(hiddenGeneral: Bool = false) async throws -> Fixture {
        let store = try await SearchStore.make()
        let alice = TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice")
        let people = [
            TestMember(user: TestIDs.user("@ava:one.test"), membership: "join", displayName: "Ava Chen"),
            TestMember(user: TestIDs.user("@ava:two.test"), membership: "join", displayName: "Ava Chen"),
            TestMember(user: TestIDs.user("@bea:fabric.test"), membership: "join", displayName: "Beatrice Avalos"),
        ]
        let ben = TestMember(user: TestIDs.user("@ben:fabric.test"), membership: "join", displayName: "Ben Ortiz")
        try await store.setRoom(review, own: .joined, name: "Design Review", alias: "#design-review:fabric.test", members: [alice])
        try await store.setRoom(design, own: .joined, name: "Design", alias: "#design:other.test", members: [alice])
        try await store.setRoom(generalHere, own: .joined, name: "General", alias: "#general:fabric.test", members: [alice] + people)
        try await store.setRoom(generalThere, own: .joined, name: "General", alias: "#general:other.test", members: [alice])
        try await store.setRoom(release, own: .joined, name: "Release Train", members: [alice])
        try await store.setRoom(direct, own: .joined, members: [alice, ben])
        try await store.setRoom(space, own: .joined, name: "Engineering", members: [alice])
        try await store.setRoom(left, own: .joined, name: "Old Room", members: [alice])
        try await store.setRoom(left, own: .left)
        if hiddenGeneral {
            try await store.setRoom(generalHidden, own: .joined, name: "General", alias: "#general:hidden.test", members: [alice])
        }
        try await store.write { txn throws(StoreFailure) in
            let spaceNid = try txn.intern(space)
            let directNid = try txn.intern(direct)
            try txn.execute(RoomShapeWrite.shape, Parameters(spaceNid, RoomKind.space.rawValue, Directness.notDirect.rawValue), effect: .bookkeeping)
            try txn.execute(RoomShapeWrite.shape, Parameters(directNid, RoomKind.room.rawValue, Directness.direct.rawValue), effect: .bookkeeping)
            for child in [review, generalHere, left] {
                let childNid = try txn.intern(child)
                try txn.execute(SpaceClosureWrite.row, Parameters(spaceNid, childNid, Int64(1)), effect: .bookkeeping)
            }
        }
        _ = try await store.drain()
        return Fixture(store: store)
    }
}
