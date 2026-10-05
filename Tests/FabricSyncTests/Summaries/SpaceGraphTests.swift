import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The space graph projection (DC 9.6) driven through real state ingest. Weaker oracle: the expected
/// closures and orders are the spec's rules worked by hand; the federation counterpart of this behaviour is
/// the integration test `grandchildThroughUnjoinedSubspaceAppears`.
@Suite(.timeLimit(.minutes(1)), .scratchDirectory)
struct SpaceGraphTests {
    /// Two joined spaces that list each other as children (A child of B, B child of A) plus a room under A:
    /// joining both commits, each closure holds the other space and the room at the depths a visited-set walk
    /// gives, and neither closure holds its own space.
    @Test func spaceCycleDoesNotHang() async throws {
        // Arrange
        let fixture = try await SpaceTestRooms.make()
        let spaces = fixture.rooms

        // Act
        try await fixture.joinSpace(spaces.a, children: [spaces.b, spaces.c])
        try await fixture.joinSpace(spaces.b, children: [spaces.a])
        let closures = try await fixture.store.read { snapshot throws(StoreFailure) in
            SpaceClosures(
                a: try SpaceChildren.descendants(of: spaces.a, in: snapshot), b: try SpaceChildren.descendants(of: spaces.b, in: snapshot))
        }
        let audit = try await fixture.store.audit([spaces.a, spaces.b])

        // Assert
        #expect(closures.a == [spaces.b, spaces.c].sorted())
        #expect(closures.b == [spaces.a, spaces.c].sorted())
        #expect(audit.isEmpty, "\(audit)")
    }

    /// A chain of 20 joined spaces records only 16 levels below its top.
    @Test func spaceClosureStopsAtSixteenLevels() async throws {
        // Arrange
        let fixture = try await SpaceTestRooms.make()
        let chain = (0..<20).map { RoomID.make("chain\($0)") }

        // Act
        for (parent, child) in zip(chain, chain.dropFirst()).reversed() {
            try await fixture.joinSpace(parent, children: [child])
        }
        let top = try await fixture.store.read { snapshot throws(StoreFailure) in try SpaceChildren.descendants(of: chain[0], in: snapshot) }

        // Assert
        #expect(top == Array(chain[1...16]).sorted())
    }

    /// Children show in spec order: valid `order` strings by bytes, then unordered children by their event's
    /// timestamp and room ID; an invalid order counts as absent, a child event with an empty `via` and a
    /// parent claim alone are not shown.
    @Test func childrenFollowSpecOrderAndClaimsAreNotShown() async throws {
        // Arrange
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

        // Act
        try await fixture.store.join(space, state: try SummaryState.room(space, type: "m.space", extra: children))
        try await fixture.store.join(
            claimant,
            state: try SummaryState.room(
                claimant, extra: [try SummaryState.event("m.space.parent", space.rawValue, #"{"via":["example.org"]}"#, in: claimant)]))
        let ordered = try await fixture.store.read { snapshot throws(StoreFailure) in try SpaceChildren.ordered(of: space, in: snapshot) }

        // Assert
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
        // Arrange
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

        // Act
        try await fixture.join(space, state: try SummaryState.room(space, type: "m.space", members: [TestMember("@bob:example.org", "join")]))
        let shown = try await fixture.read { snapshot throws(StoreFailure) in try SpaceChildren.ordered(of: space, in: snapshot) }
        let below = try await fixture.read { snapshot throws(StoreFailure) in try SpaceChildren.descendants(of: space, in: snapshot) }

        // Assert
        #expect(shown == [endorsed])
        #expect(below == [endorsed])
    }
}

/// A summary store with three rooms for space tests.
private struct SpaceTestRooms {
    /// The store.
    let store: SummaryFixture
    /// The rooms.
    let rooms: SpaceRooms

    /// A fresh store.
    static func make() async throws -> SpaceTestRooms {
        SpaceTestRooms(
            store: try await SummaryFixture.make(), rooms: SpaceRooms(a: RoomID.make("spaceA"), b: RoomID.make("spaceB"), c: RoomID.make("roomC")))
    }

    /// Joins `space` as a space whose `m.space.child` events list `children`.
    func joinSpace(_ space: RoomId, children: [RoomId]) async throws {
        let events = try children.map { child in
            try SummaryState.event("m.space.child", child.rawValue, #"{"via":["example.org"]}"#, in: space)
        }
        try await store.join(space, state: try SummaryState.room(space, type: "m.space", extra: events))
    }
}

/// The rooms of the cycle test.
private struct SpaceRooms {
    /// Space A.
    let a: RoomId
    /// Space B.
    let b: RoomId
    /// A room under A.
    let c: RoomId
}

/// The closures of the two spaces.
private struct SpaceClosures: Sendable {
    /// A's descendants.
    let a: [RoomId]
    /// B's descendants.
    let b: [RoomId]
}
