import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch

/// Names that tolerate one typing mistake (spec T7): a typed word of four letters or more still finds a conversation or
/// a person whose name has a word beginning with it but for one edit from its fourth letter on, ranked below the names
/// that begin with it exactly (R12), under the caller's access, at a bounded cost.
@Suite(.serialized, .scratchDirectory)
struct NameTyposTests {
    /// One edit: a letter added, removed or replaced, or two adjacent letters swapped, from the fourth letter on; never
    /// in the first three letters, never for a word of three letters or fewer, never two edits. Mistakes caught: a
    /// mistake allowed in the first three letters ("rleease" finding "release"), a short word corrected ("mra" finding
    /// "market"), two edits allowed.
    @Test func oneEditFromTheFourthLetterOn() {
        // Arrange
        let cases: [(word: String, typed: String, found: Bool)] = [
            ("marketing", "marketnig", true), ("marketing", "markting", true), ("marketing", "markeeting", true), ("marketing", "marketimg", true),
            ("marketing", "marketing", true), ("marketing", "market", true), ("release", "rleease", false), ("market", "mra", false),
            ("market", "mar", false), ("marketing", "marketngi", false), ("marketing", "maxketing", false), ("benjamin", "benjamon", true),
        ]

        // Act
        let answers = cases.map { NameTypos.begins($0.word, within: $0.typed) }

        // Assert
        #expect(answers == cases.map(\.found), "\(zip(cases, answers).filter { $0.0.found != $0.1 }.map(\.0))")
    }

    /// The lists: "relaese" offers Release Train and "avaols" Beatrice Avalos, each only through the mistake; a mistake
    /// in the first three letters ("rleease") offers nothing. Exact beginnings come first: "genera" lists General Chat
    /// before Generic Ideas, "generi" the other way round; a caller who may see only General Chat is offered only it,
    /// corrected or not. Mistakes caught: the corrected names ranked before the exact ones, the second pass ignoring the
    /// caller's access, no second pass at all.
    @Test func listsOfferANameTypedWithOneMistakeAfterTheExactOnes() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let alice = TestMember(user: SearchStore.alice, membership: "join", displayName: "Alice")
        let general = TestIDs.room("generalChat")
        let generic = TestIDs.room("genericIdeas")
        let release = TestIDs.room("release")
        let team = TestIDs.room("team")
        try await store.setRoom(general, own: .joined, name: "General Chat", members: [alice])
        try await store.setRoom(generic, own: .joined, name: "Generic Ideas", members: [alice])
        try await store.setRoom(release, own: .joined, name: "Release Train", members: [alice])
        try await store.setRoom(
            team, own: .joined, name: "Team",
            members: [alice, TestMember(user: TestIDs.user("@bea:fabric.test"), membership: "join", displayName: "Beatrice Avalos")])
        _ = try await store.drain()
        let every = Self.resolver(store, visibility: .everyConversation)
        let limited = Self.resolver(store, visibility: .only([general, team]))

        // Act
        let relaese = try await every.conversations(beginning: "relaese", limit: 10).map(\.roomID)
        let rleease = try await every.conversations(beginning: "rleease", limit: 10).map(\.roomID)
        let genera = try await every.conversations(beginning: "genera", limit: 10).map(\.roomID)
        let generi = try await every.conversations(beginning: "generi", limit: 10).map(\.roomID)
        let limitedGeneri = try await limited.conversations(beginning: "generi", limit: 10).map(\.roomID)
        let avaols = try await every.people(beginning: "avaols", limit: 10).map(\.userID)
        await store.close()

        // Assert
        #expect(relaese == [release])
        #expect(rleease.isEmpty)
        #expect(genera == [general, generic])
        #expect(generi == [generic, general])
        #expect(limitedGeneri == [general])
        #expect(avaols == [TestIDs.user("@bea:fabric.test")])
    }

    /// The second pass costs one statement on the typed words' first three letters, at most 200 rows: the conversations
    /// after "glaas" read the same statements, steps and rows over 5,000 rooms as over 500, and list the three glass
    /// rooms. Mistake caught: a pass that reads every room's name to compare (its work grows with the rooms).
    @Test func theSecondPassCostsTheSameAtFiveHundredAndFiveThousandRooms() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let glass = ["Glass Experiments", "Glass Studio", "Stained Glass"].enumerated().map { (room: TestIDs.room("glass\($0.offset)"), name: $0.element) }
        try await store.setRooms(named: glass + DirectorySearchTests.filler(0..<497))
        let resolver = Self.resolver(store, visibility: .everyConversation)
        let atFiveHundred = try await Self.work(of: "glaas", on: resolver, in: store)
        try await store.setRooms(named: DirectorySearchTests.filler(497..<4_997))

        // Act
        let atFiveThousand = try await Self.work(of: "glaas", on: resolver, in: store)
        let rooms = try await resolver.conversations(beginning: "glaas", limit: 24).map(\.roomID)
        await store.close()

        // Assert
        #expect(Set(rooms) == Set(glass.map(\.room)))
        #expect(atFiveThousand == atFiveHundred)
    }

    /// A resolver over `store` for Alice.
    static func resolver(_ store: SearchStore, visibility: ConversationVisibility) -> DirectoryValueResolver {
        DirectoryValueResolver(
            readers: store.readers, account: SearchStore.alice, damage: RecordingDamage(), use: NoSearchUse(), visibility: visibility,
            now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    /// The read work of one conversation list for `text`.
    static func work(of text: String, on resolver: DirectoryValueResolver, in store: SearchStore) async throws -> StoreReadReading {
        let before = StoreReadWork.of(store.location.paths.store).reading
        _ = try await resolver.conversations(beginning: text, limit: 24)
        return StoreReadWork.of(store.location.paths.store).reading - before
    }
}
