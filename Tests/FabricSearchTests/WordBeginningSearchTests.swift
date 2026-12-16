import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

@testable import FabricSearch

/// The owner's two reports of 2026-11-16 ("search" finding "research"; a match "if a letter is there") and the rules
/// that answer them (DC 14.5, 14.6): a term matches at a word's beginning, whole-word hits come first, paging crosses
/// the two groups with no hit twice and none lost, the marked text is what matched, and one typed letter offers only
/// the rooms and people whose shown name has a word beginning with it.
@Suite(.serialized, .scratchDirectory)
struct WordBeginningSearchTests {
    /// The owner's first report (spec M9; the interim order of the brief's O1): "search" lists "search" and "the searches" (whole word first), then "searching" and
    /// "Searchlight", newest first in each group, and never "research" or "researched", the newest messages of all.
    /// Mistakes caught: the old substring rule (research listed first, as the newest), the groups merged by time
    /// (searching before search).
    @Test func searchFindsWordsThatBeginWithItWholeWordsFirstNeverResearch() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("words")
        try await store.store(
            [
                TestEvent.text("search", "the search box", at: 1_000), TestEvent.text("searching", "still searching", at: 2_000),
                TestEvent.text("searches", "two searches today", at: 3_000), TestEvent.text("light", "Searchlight on", at: 4_000),
                TestEvent.text("research", "research notes", at: 5_000), TestEvent.text("researched", "we researched it", at: 6_000),
            ], in: room)

        // Act
        let hits = try await store.searchAll("search").map(\.event)
        let typing = try await store.searchAll("sear").map(\.event)
        let quoted = try await store.searchAll("\"search\"").map(\.event)

        // Assert
        #expect(hits == ["search", "light", "searches", "searching"].map(TestIDs.event))
        #expect(typing == ["light", "searches", "searching", "search"].map(TestIDs.event))
        #expect(quoted == [TestIDs.event("search")])
        await store.close()
    }

    /// Paging crosses the boundary between the groups exactly (the interim order of O1, DC 14.5 "Order"): with 37 whole-word hits and 50 word-beginning hits
    /// interleaved in time (and 25 messages holding the term inside a word), and again with exactly 30 whole-word hits
    /// so the first page ends on the boundary, every page in turn lists the oracle's order, each hit once, and none is
    /// lost. Mistakes caught: a word-beginning page that does not skip whole-word hits (a hit repeated across the
    /// boundary), a page that fills on the first group's last hit and answers "no more" (the second group lost), a
    /// cursor that forgets its group (the first group read again).
    @Test(arguments: [37, 30])
    func pagingCrossesTheGroupBoundaryWithoutRepeatOrLoss(whole: Int) async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("deploys")
        var generator = SplitMix64(seed: UInt64(whole))
        let kinds = (Array(repeating: 0, count: whole) + Array(repeating: 1, count: 50) + Array(repeating: 2, count: 25)).shuffled(using: &generator)
        var events: [TestEvent] = []
        var expectedWhole: [EventId] = []
        var expectedBeginning: [EventId] = []
        for (index, kind) in kinds.enumerated() {
            let name = "m\(index)"
            let body: String
            switch kind {
            case 0:
                body = "deploy number \(index)"
                expectedWhole.append(TestIDs.event(name))
            case 1:
                body = index % 2 == 0 ? "deployment \(index)" : "Deploys \(index)"
                expectedBeginning.append(TestIDs.event(name))
            default:
                body = "redeploy \(index)"
            }
            events.append(TestEvent.text(name, body, at: Int64(1_000 + index)))
        }
        try await store.store(events, in: room, perTransaction: 50)
        let session = SearchSession(readers: store.readers, damage: RecordingDamage())
        let query = SearchQuery(text: UserText("deploy"), scope: .account, sequence: 1)

        // Act
        var pages: [[EventId]] = []
        guard case .page(var page) = try await session.firstPage(query) else {
            throw SearchStoreError.superseded
        }
        pages.append(page.hits.map(\.event))
        while case .more(let cursor) = page.continuation, pages.count < 10 {
            guard case .page(let next) = try await session.nextPage(query, after: cursor) else {
                throw SearchStoreError.superseded
            }
            page = next
            pages.append(page.hits.map(\.event))
        }
        let listed = pages.flatMap(\.self)

        // Assert
        #expect(expectedWhole.count == whole)
        #expect(expectedBeginning.count == 50)
        #expect(listed == expectedWhole.reversed() + expectedBeginning.reversed())
        #expect(Set(listed).count == listed.count)
        #expect(pages.map(\.count) == Self.pageSizes(of: whole + 50))
        #expect(page.continuation == .end)
        await store.close()
    }

    /// Full pages of `SearchSession.pageSize`, then the rest.
    static func pageSizes(of total: Int) -> [Int] {
        let size = SearchSession.pageSize
        return Array(repeating: size, count: total / size) + (total % size == 0 ? [] : [total % size])
    }

    /// One letter and two letters find whole words only (spec M17, M24), never every message that holds the letter or a word that
    /// begins with them; a code word is found by its parts and whole, a mention by the user's name. Mistakes caught: a
    /// short term matched as a substring or a word's beginning (one letter listing every message).
    @Test func shortTermsFindWholeWordsAndCodeIsFoundByItsParts() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("code")
        try await store.store(
            [
                TestEvent.text("article", "a quick note", at: 1_000), TestEvent.text("apple", "apples and pears", at: 2_000),
                TestEvent.text("snake", "rename snake_case_name now", at: 3_000), TestEvent.text("ticket", "see PR-1234 first", at: 4_000),
                TestEvent.text("mention", "ask @dana:example.org", at: 5_000),
            ], in: room)

        // Act
        let letter = try await store.searchAll("a").map(\.event)
        let twoLetters = try await store.searchAll("ap").map(\.event)
        let part = try await store.searchAll("case").map(\.event)
        let whole = try await store.searchAll("snake_case_name").map(\.event)
        let number = try await store.searchAll("1234").map(\.event)
        let ticket = try await store.searchAll("pr-1234").map(\.event)
        let mention = try await store.searchAll("dana").map(\.event)
        let server = try await store.searchAll("xample").map(\.event)

        // Assert
        #expect(letter == [TestIDs.event("article")])
        #expect(twoLetters.isEmpty)
        #expect(part == [TestIDs.event("snake")])
        #expect(whole == [TestIDs.event("snake")])
        #expect(number == [TestIDs.event("ticket")])
        #expect(ticket == [TestIDs.event("ticket")])
        #expect(mention == [TestIDs.event("mention")])
        #expect(server.isEmpty)
        await store.close()
    }

    /// What a result row marks is what matched (DESIGN.md 3.6.3; spec M9, M17, M20, M26; H4): "search" marks "search" and
    /// the whole word "Searching" it begins, never the "search" inside "research"; "api" after a script without spaces
    /// marks the whole "apis"; "a" marks the word "a" and no other letter a; a quoted phrase marks the whole phrase and
    /// not a longer word; a script without spaces marks its sequence anywhere and no more; a name marks only the typed
    /// part at a word's beginning ("Search" of "Searchlight"). Mistakes caught: the old marking of every substring (a
    /// fragment inside a word marked), a phrase split into words marked separately with its quotes, a message's word
    /// marked only as far as the term (the card and the panel marking one word two ways, H4).
    @Test func marksAreWhatMatched() {
        // Arrange
        let text = "Research on search: Searching a database"

        // Act
        let search = Self.marked(text, "search", .message)
        let afterUnspaced = Self.marked("中文apis", "api", .message)
        let unspacedBeginning = Self.marked("東京の部屋です", "部屋", .message)
        let crew = Self.marked("Searchlight crew", "search", .name)
        let letter = Self.marked(text, "a", .message)
        let phrase = Self.marked("hello worldwide, hello world", "\"hello world\"", .message)
        let unspaced = Self.marked("東京の部屋", "部屋", .message)
        let name = Self.marked("Sales and Design", "s", .name)
        let server = Self.marked("pinged @dana:example.org", "dana xample", .message)

        // Assert
        #expect(search == ["search", "Searching"])
        #expect(afterUnspaced == ["apis"])
        #expect(unspacedBeginning == ["部屋"])
        #expect(crew == ["Search"])
        #expect(letter == ["a"])
        #expect(phrase == ["hello world"])
        #expect(unspaced == ["部屋"])
        #expect(name == ["S"])
        #expect(server == ["dana"])
    }

    /// The marked pieces of `text` for `query` under `rule`, in order.
    static func marked(_ text: String, _ query: String, _ rule: SearchMarkRule) -> [String] {
        SearchMarks.ranges(in: text, query: query, rule: rule).map { String(text[$0]) }
    }

    /// The owner's second report, in the suggestions panel and the people search (spec M17, M26: word beginnings from
    /// the first letter, never inside a word; the interim narrows M25, see DC 14.6): one typed letter offers a room
    /// only when a word of its name or its address's local part begins with it (a room without either: its members'
    /// names, the account's own left out), never for its topic, a member of a named room, the
    /// server in its address or the account's own name in a direct message; a person only by display name or the
    /// beginning of the user ID, never by the server's name. Mistakes caught: the old directory rule (every room and
    /// person on company.test offered for "c", the named room for its topic and member, every direct message for the
    /// account's own initial), the trigram table's substring ("sig" offering Design).
    @Test func oneLetterOffersOnlyRoomsAndPeopleWhoseNameBeginsWithIt() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let carol = TestIDs.user("@carol:company.test")
        let bob = TestIDs.user("@bob:company.test")
        let dave = TestIDs.user("@dave:company.test")
        let design = TestIDs.room("design")
        let sales = TestIDs.room("sales")
        let crew = TestIDs.room("crew")
        let direct = TestIDs.room("direct")
        let roadmap = TestIDs.room("roadmap")
        let alice = TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice")
        try await store.setRoom(
            design, own: .joined, name: "Design", alias: "#design:company.test", topic: "sales and support",
            members: [alice, TestMember(user: carol, membership: "join", displayName: "Carol Smith"), TestMember(user: dave, membership: "join", displayName: "Dave")])
        try await store.setRoom(sales, own: .joined, name: "Sales", alias: "#sales:company.test")
        try await store.setRoom(crew, own: .joined, alias: "#crew:company.test")
        try await store.setRoom(roadmap, own: .joined, name: "Q3 Planning", alias: "#roadmap:company.test")
        try await store.setRoom(direct, own: .joined, members: [alice, TestMember(user: bob, membership: "join", displayName: "Bob Stone")])
        _ = try await store.drain()
        let search = DirectorySearch(readers: store.readers, damage: RecordingDamage(), account: SearchStore.alice)

        // Act
        let roomsS = Set(try await search.rooms(matching: UserText("s"), limit: 10))
        let roomsC = Set(try await search.rooms(matching: UserText("c"), limit: 10))
        let roomsA = Set(try await search.rooms(matching: UserText("a"), limit: 10))
        let roomsInside = try await search.rooms(matching: UserText("sig"), limit: 10)
        let roomsDes = try await search.rooms(matching: UserText("des"), limit: 10)
        let roomsMember = try await search.rooms(matching: UserText("bob"), limit: 10)
        let roomsAddress = try await search.rooms(matching: UserText("road"), limit: 10)
        let peopleC = Set(try await search.people(matching: UserText("c"), limit: 10).map(\.user))
        let peopleS = Set(try await search.people(matching: UserText("s"), limit: 10).map(\.user))
        let peopleInside = try await search.people(matching: UserText("tone"), limit: 10)
        let peopleById = try await search.people(matching: UserText("dave:company"), limit: 10).map(\.user)

        // Assert
        #expect(roomsS == [sales, direct])
        #expect(roomsC == [crew])
        #expect(roomsA.isEmpty)
        #expect(roomsInside.isEmpty)
        #expect(roomsDes == [design])
        #expect(roomsMember == [direct])
        #expect(roomsAddress == [roadmap])
        #expect(peopleC == [carol])
        #expect(peopleS == [carol, bob])
        #expect(peopleInside.isEmpty)
        #expect(peopleById == [dave])
        await store.close()
    }
}
