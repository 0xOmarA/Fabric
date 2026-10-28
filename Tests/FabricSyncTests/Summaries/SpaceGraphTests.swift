import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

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
