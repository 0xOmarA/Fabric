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
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver()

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
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver()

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

    @Test func aFailedLookupIsNeverToldAsNotFound() async throws {
        let fixture = try await Fixture.make()
        let root = fixture.store.root
        await fixture.store.close()
        try await StoreSurgery.corruptFirstLeafHeader(root: root, of: .peopleWord)
        try await StoreSurgery.corruptFirstLeafHeader(root: root, of: .roomWord)
        let store = try await SearchStore.open(root: root)
        let damage = RecordingDamage()
        let resolver = DirectoryValueResolver(
            readers: store.readers, account: SearchStore.alice, damage: damage)

        let person = await resolver.resolve(person: .name("Ava Chen"))
        let conversation = await resolver.resolve(conversation: .name("General"))
        await store.close()

        #expect(person == .lookupFailed)
        #expect(conversation == .lookupFailed)
        #expect(damage.targets.contains(.directories))
    }

    @Test func listsOrderMatchesByPrefixThenName() async throws {
        let fixture = try await Fixture.make()
        let resolver = fixture.resolver()
        let people = try await resolver.people(beginning: "av", limit: 10).map(\.userID)
        let rooms = try await resolver.conversations(beginning: "re", limit: 10).map(\.roomID)
        let popover = try await resolver.conversations(beginning: "", limit: 3).map(\.roomID)
        await fixture.store.close()

        let avaOne = TestIDs.user("@ava:one.test")
        let avaTwo = TestIDs.user("@ava:two.test")
        let bea = TestIDs.user("@bea:fabric.test")
        #expect(people == [avaOne, avaTwo, bea])
        #expect(rooms == [Fixture.release, Fixture.review])
        #expect(popover == [Fixture.direct, Fixture.design, Fixture.review])
    }
}

/// An account (Alice) with people on three servers and conversations named alike.
private struct Fixture {
    static let review = TestIDs.room("review")
    static let design = TestIDs.room("design")
    static let generalHere = TestIDs.room("generalHere")
    static let generalThere = TestIDs.room("generalThere")
    static let release = TestIDs.room("release")
    static let direct = TestIDs.room("direct")
    static let space = TestIDs.room("engineering")
    static let left = TestIDs.room("left")
    static let benPerson = ResolvedPerson(userID: TestIDs.user("@ben:fabric.test"), displayName: "Ben Ortiz")
    static let avaOne = ResolvedPerson(userID: TestIDs.user("@ava:one.test"), displayName: "Ava Chen")
    static let avaTwo = ResolvedPerson(userID: TestIDs.user("@ava:two.test"), displayName: "Ava Chen")
    static let general = ResolvedConversation(roomID: generalHere, name: "General")
    static let bothGenerals = [general, ResolvedConversation(roomID: generalThere, name: "General")]

    /// The store.
    let store: SearchStore

    func resolver() -> DirectoryValueResolver {
        DirectoryValueResolver(readers: store.readers, account: SearchStore.alice, damage: RecordingDamage())
    }

    static func make() async throws -> Fixture {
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
        try await store.write { txn throws(StoreFailure) in
            let spaceNid = try txn.intern(space)
            let directNid = try txn.intern(direct)
            try txn.execute(TestTimelineSQL.writeShape, Parameters(spaceNid, RoomKind.space.rawValue, Directness.notDirect.rawValue), effect: .bookkeeping)
            try txn.execute(TestTimelineSQL.writeShape, Parameters(directNid, RoomKind.room.rawValue, Directness.direct.rawValue), effect: .bookkeeping)
            for child in [review, generalHere, left] {
                let childNid = try txn.intern(child)
                try txn.execute(TestTimelineSQL.writeClosure, Parameters(spaceNid, childNid, Int64(1)), effect: .bookkeeping)
            }
        }
        _ = try await store.drain()
        return Fixture(store: store)
    }
}
