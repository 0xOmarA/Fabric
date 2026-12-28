import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The space graph projection (DC 9.6) driven through real state ingest. Weaker oracle: the expected
/// closures and orders are the spec's rules worked by hand; the federation counterpart of this behaviour is
/// the integration test `grandchildThroughUnjoinedSubspaceAppears`.
///
/// The walk's termination is proven by counting: `SpaceGraph.walk` reads each node's edges through a closure the
/// test wraps, so a cycle that loops, or a chain walked past its depth limit, reads more edges than the exact
/// number asserted. No test here depends on time.
@Suite(.scratchDirectory)
struct SpaceGraphClosureTests {
    @Test func aSubspaceLinkRefreshesOnlyTheHierarchyItChanges() async throws {
        let fixture = try await SpaceTestRooms.make()
        let (root, branch, room) = (fixture.rooms.a, fixture.rooms.b, fixture.rooms.c)
        try await fixture.joinSpace(root, children: [branch])
        try await fixture.joinSpace(branch, children: [])
        let server = ScriptedSendServer()
        let path = "GET /_matrix/client/v1/rooms/\(root.rawValue)/hierarchy?limit=10"
        let linked = #"{"room_id":"\#(room.rawValue)","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[]}"#
        server.script(path, first: [.json(#"{"rooms":[]}"#), .json(#"{"rooms":[\#(linked)]}"#)])
        let cache = SpaceHierarchyCache(
            sender: server, account: fixture.store.schema.store.account, writer: fixture.store.writer, readers: fixture.store.readers,
            time: ManualTimeSource().timeSource, pageSize: try SpaceHierarchyPageSize(10))
        let first = try await cache.open(root, trace: .random())
        try await fixture.joinSpace(RoomID.make("other"), children: [room])
        let reused = try await cache.open(root, trace: .random())
        #expect(reused == first && server.requests.count == 1)
        try await fixture.joinSpace(branch, children: [room])
        let refreshed = try await cache.open(root, trace: .random())
        let again = try await cache.open(root, trace: .random())
        #expect(refreshed.rooms.map(\.roomId) == [room])
        #expect(again == refreshed && server.requests.count == 2)
    }

    /// Two joined spaces that list each other as children (A child of B, B child of A) plus a room C under A:
    /// walking below A reads the edges of A, B and C exactly once each and gives B and C at depth 1; walking below
    /// B reads each once too and gives A at depth 1 and C at depth 2. The stored closures hold the same rooms,
    /// neither holds its own space, and the audit finds nothing.
    @Test func spaceCycleReadsEachSpaceEdgeOnce() async throws {
        let fixture = try await SpaceTestRooms.make()
        let spaces = fixture.rooms
        try await fixture.joinSpace(spaces.a, children: [spaces.b, spaces.c])
        try await fixture.joinSpace(spaces.b, children: [spaces.a])

        let belowA = try await fixture.countedWalk(from: spaces.a)
        let belowB = try await fixture.countedWalk(from: spaces.b)
        let closures = try await fixture.store.read { snapshot throws(StoreFailure) in
            (
                a: try SpaceChildren.descendants(of: spaces.a, in: snapshot), b: try SpaceChildren.descendants(of: spaces.b, in: snapshot))
        }
        let audit = try await fixture.store.audit([spaces.a, spaces.b])

        #expect(belowA.reads.sorted() == [spaces.a, spaces.b, spaces.c].sorted())
        #expect(belowA.depths == [spaces.b: 1, spaces.c: 1])
        #expect(belowB.reads.sorted() == [spaces.a, spaces.b, spaces.c].sorted())
        #expect(belowB.depths == [spaces.a: 1, spaces.c: 2])
        #expect(closures.a == [spaces.b, spaces.c].sorted())
        #expect(closures.b == [spaces.a, spaces.c].sorted())
        #expect(audit.isEmpty, "\(audit)")
    }

    /// Below the top of a chain of 20 joined spaces, joined in one sync commit, the walk reads the edges of exactly
    /// the first 16 spaces, one read per level, and records the 16 spaces below the top at depths 1 to 16; the stored
    /// closure of the top holds the same 16 spaces.
    @Test func spaceChainOfTwentyIsWalkedSixteenLevelsWithOneEdgeReadPerLevel() async throws {
        let fixture = try await SpaceTestRooms.make()
        let chain = (0..<20).map { RoomID.make("chain\($0)") }
        try await fixture.store.join(try zip(chain, chain.dropFirst()).map { parent, child in try SpaceTestRooms.space(parent, children: [child]) })

        let walk = try await fixture.countedWalk(from: chain[0])
        let top = try await fixture.store.read { snapshot throws(StoreFailure) in try SpaceChildren.descendants(of: chain[0], in: snapshot) }

        #expect(walk.reads == Array(chain[0..<16]))
        #expect(walk.depths == Dictionary(uniqueKeysWithValues: (1...16).map { (chain[$0], Int64($0)) }))
        #expect(top == Array(chain[1...16]).sorted())
    }

    /// Children show in spec order: valid `order` strings by bytes, then unordered children by their event's
    /// timestamp and room ID; an invalid order counts as absent, and a child event with an empty `via` and a
    /// parent claim alone are not shown.
    @Test func childrenShowInSpecOrderWhileEmptyViasAndBareParentClaimsStayHidden() async throws {
        let fixture = try await SpaceTestRooms.make()
        let space = RoomID.make("ordered")
        let rooms = ["ord1", "ord2", "late", "early", "bad", "gone"].map(RoomID.make)
        let children = try [
            SummaryState.event("m.space.child", rooms[0].rawValue, #"{"via":["example.org"],"order":"b"}"#, in: space),
            SummaryState.event("m.space.child", rooms[1].rawValue, #"{"via":["example.org"],"order":"A"}"#, in: space),
            SummaryState.event("m.space.child", rooms[2].rawValue, #"{"via":["example.org"]}"#, in: space, timestamp: 9_000),
            SummaryState.event("m.space.child", rooms[3].rawValue, #"{"via":["example.org"]}"#, in: space, timestamp: 1_000),
            SummaryState.event("m.space.child", rooms[4].rawValue, #"{"via":["example.org"],"order":"\u0007"}"#, in: space, timestamp: 5_000),
            SummaryState.event("m.space.child", rooms[5].rawValue, #"{"via":[]}"#, in: space),
        ]
        let claimant = RoomID.make("claimant")

        try await fixture.store.join(space, state: try SummaryState.room(space, type: "m.space", extra: children))
        try await fixture.store.join(
            claimant,
            state: try SummaryState.room(
                claimant, extra: [try SummaryState.event("m.space.parent", space.rawValue, #"{"via":["example.org"]}"#, in: claimant)]))
        let ordered = try await fixture.store.read { snapshot throws(StoreFailure) in try SpaceChildren.ordered(of: space, in: snapshot) }

        #expect(ordered == [rooms[1], rooms[0], rooms[3], rooms[4], rooms[2]])
    }
}

/// Canonical parents (DC 9.6, element-meta#306): checked against the parent's power levels.
@Suite(.scratchDirectory)
struct SpaceParentTests {
    /// A room joined before its space claims the space as canonical parent twice, once from a user the space
    /// lets add children and once from one it does not: when the space is joined, only the first room shows
    /// under it, with no `m.space.child` event in the space.
    @Test func canonicalParentWithPowerIsShownAndOtherClaimsAreNot() async throws {
        let fixture = try await SummaryFixture.make()
        let space = RoomID.make("parentSpace")
        let endorsed = RoomID.make("endorsed")
        let unendorsed = RoomID.make("unendorsed")
        let parent = #"{"via":["example.org"],"canonical":true}"#
        try await fixture.join(
            endorsed, state: try SummaryState.room(endorsed, extra: [try SummaryState.event("m.space.parent", space.rawValue, parent, in: endorsed)]))
        try await fixture.join(
            unendorsed,
            state: try SummaryState.room(
                unendorsed,
                members: [TestMember("@bob:example.org", "join")],
                extra: [try SummaryState.event("m.space.parent", space.rawValue, parent, in: unendorsed, sender: "@bob:example.org")]))

        try await fixture.join(space, state: try SummaryState.room(space, type: "m.space", members: [TestMember("@bob:example.org", "join")]))
        let shown = try await fixture.read { snapshot throws(StoreFailure) in try SpaceChildren.ordered(of: space, in: snapshot) }
        let below = try await fixture.read { snapshot throws(StoreFailure) in try SpaceChildren.descendants(of: space, in: snapshot) }

        #expect(shown == [endorsed])
        #expect(below == [endorsed])
    }
}

/// A summary store with three rooms for space tests.
private struct SpaceTestRooms {
    let store: SummaryFixture
    let rooms: SpaceRooms

    /// A fresh store.
    static func make() async throws -> SpaceTestRooms {
        SpaceTestRooms(
            store: try await SummaryFixture.make(), rooms: SpaceRooms(a: RoomID.make("spaceA"), b: RoomID.make("spaceB"), c: RoomID.make("roomC")))
    }

    /// Joins `space` as a space whose `m.space.child` events list `children`.
    func joinSpace(_ space: RoomId, children: [RoomId]) async throws {
        let join = try Self.space(space, children: children)
        try await store.join(join.room, state: join.state)
    }

    /// The join of `space` as a space whose `m.space.child` events list `children`.
    static func space(_ space: RoomId, children: [RoomId]) throws -> RoomJoin {
        let events = try children.map { child in
            try SummaryState.event("m.space.child", child.rawValue, #"{"via":["example.org"]}"#, in: space)
        }
        return RoomJoin(room: space, state: try SummaryState.room(space, type: "m.space", extra: events))
    }

    /// The closure walk below `space` on a snapshot, with every node whose edges it read, in read order.
    func countedWalk(from space: RoomId) async throws -> CountedWalk {
        try await store.read { snapshot throws(StoreFailure) in
            guard case .interned(let top) = try snapshot.lookup(space) else {
                throw Fixture.failure("\(space) is not interned")
            }
            var reads: [RoomNid] = []
            let depths = try SpaceGraph.walk(from: top) { node throws(StoreFailure) in
                reads.append(node)
                return try SpaceGraph.displayedChildren(of: node, in: snapshot)
            }
            var named: [RoomId: Int64] = [:]
            for (room, depth) in depths {
                named[try Self.identifier(of: room, in: snapshot)] = depth
            }
            var readRooms: [RoomId] = []
            for room in reads {
                readRooms.append(try Self.identifier(of: room, in: snapshot))
            }
            return CountedWalk(reads: readRooms, depths: named)
        }
    }

    /// The room ID behind an interned integer.
    private static func identifier(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomId {
        guard case .interned(let id) = try snapshot.identifier(of: room) else {
            throw Fixture.failure("room \(room) has no identifier")
        }
        return id
    }
}

/// One closure walk: the nodes whose edges it read, in order, and the depths it found.
private struct CountedWalk: Sendable {
    /// Every node whose edges the walk read, once per read.
    let reads: [RoomId]
    /// The descendants found, with their depth.
    let depths: [RoomId: Int64]
}

/// The rooms of the cycle test.
private struct SpaceRooms {
    let a: RoomId
    let b: RoomId
    /// A room under A.
    let c: RoomId
}
