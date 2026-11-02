import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Placing a room in a space and taking it out (W4.2, W12.2; R058, R139; `spaces.md`): the edits `SpacePlacement`
/// decides from the store, the `via` it names, the canonical parent it writes only where the account may and only once,
/// and the refusals before anything is queued.
@Suite(.scratchDirectory)
struct SpacePlacementTests {
    /// The space.
    static let space = try! RoomId("!space:example.org")
    /// A second space.
    static let otherSpace = try! RoomId("!other-space:example.org")
    /// The room placed.
    static let room = try! RoomId("!room:example.org")
    /// The account's own server.
    static let own = try! ServerName("example.org")

    /// What placing `room` in `space` decides in the harness's store.
    static func place(_ room: RoomId, in space: RoomId, _ harness: AdminHarness) async throws -> SpacePlacementDecision {
        try await harness.read { snapshot throws(StoreFailure) in try SpacePlacement(user: AdminHarness.me).placing(room, in: space, in: snapshot) }
    }

    /// What taking `room` out of `space` decides in the harness's store.
    static func remove(_ room: RoomId, from space: RoomId, _ harness: AdminHarness) async throws -> SpacePlacementDecision {
        try await harness.read { snapshot throws(StoreFailure) in try SpacePlacement(user: AdminHarness.me).removing(room, from: space, in: snapshot) }
    }

    /// Placing a room where the account may send both events writes the space's child with a `via` led by the own
    /// server and then the room's busiest other servers (at most three), and the room's canonical parent naming the
    /// space with the space's own `via`.
    @Test func placingWritesTheChildAndACanonicalParentWithRankedVia() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(harness, Self.space, type: "m.space", power: AdminRooms.bothAdmin)
        let others = try ["@b1:big.org", "@b2:big.org", "@c:small.org", "@d1:busy.org", "@d2:busy.org", "@d3:busy.org"].map { try UserId($0) }
        try await AdminRooms.join(harness, Self.room, power: AdminRooms.bothAdmin, others: others)

        // Act
        let decision = try await Self.place(Self.room, in: Self.space, harness)

        // Assert
        let child = try SpaceChildFields(via: [Self.own, try ServerName("busy.org"), try ServerName("big.org")], order: nil, suggestion: .notSuggested)
        let parent = try SpaceParentFields(via: [Self.own], canonical: .canonical)
        #expect(
            decision
                == .plan(
                    SpacePlacementPlan(
                        edits: [.spaceChild(space: Self.space, child: Self.room, .set(child)), .spaceParent(child: Self.room, parent: Self.space, .set(parent))],
                        parent: .written(.canonical))))
    }

    /// Without the power to send `m.space.parent` in the room, only the space's child event is written and the outcome
    /// names the parent half that was not; an existing child's `order` and `suggested` are kept.
    @Test func placementWithoutPowerInTheChildWritesOnlyTheChildAndSaysSo() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let existing = try AdminRooms.state("m.space.child", Self.room.rawValue, #"{"via":["gone.org"],"order":"k","suggested":true}"#, in: Self.space)
        try await AdminRooms.join(harness, Self.space, type: "m.space", power: AdminRooms.bothAdmin, extra: [existing])
        try await AdminRooms.join(harness, Self.room)

        // Act
        let decision = try await Self.place(Self.room, in: Self.space, harness)

        // Assert
        let child = try SpaceChildFields(via: [Self.own], order: SpaceOrderString("k"), suggestion: .suggested)
        guard case .plan(let plan) = decision else {
            Issue.record("the placement was refused: \(decision)")
            return
        }
        #expect(plan.edits == [.spaceChild(space: Self.space, child: Self.room, .set(child))])
        guard case .notWritten(.denied(.belowLevel(let required))) = plan.parent else {
            Issue.record("the parent half is \(plan.parent)")
            return
        }
        #expect(required.level == 50)
    }

    /// Adding a space to a space that its known descendants already include would make a loop (`spaces.md`), whatever
    /// the account's power: refused, read from the space graph the summary projections keep.
    @Test func addingASpaceToItsOwnDescendantIsRefused() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let contains = try SummaryState.event("m.space.child", Self.otherSpace.rawValue, #"{"via":["example.org"]}"#, in: Self.space)
        try await fixture.join(Self.otherSpace, state: try SummaryState.room(Self.otherSpace, type: "m.space"))
        try await fixture.join(Self.space, state: try SummaryState.room(Self.space, type: "m.space", extra: [contains]))

        // Act
        let loop = try await fixture.read { snapshot throws(StoreFailure) in
            try SpacePlacement(user: AdminHarness.me).placing(Self.space, in: Self.otherSpace, in: snapshot)
        }
        let forward = try await fixture.read { snapshot throws(StoreFailure) in
            try SpacePlacement(user: AdminHarness.me).placing(Self.otherSpace, in: Self.space, in: snapshot)
        }

        // Assert
        #expect(loop == .refused(.wouldLoop))
        guard case .refused(.belowChildLevel) = forward else {
            Issue.record("the forward placement was \(forward)")
            return
        }
    }

    /// A space cannot contain itself, a room that is not a space cannot hold children, and an account below the space's
    /// `m.space.child` level is refused; nothing is planned.
    @Test func selfPlacementAndMissingPowerAreRefusedBeforeQueueing() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(harness, Self.space, type: "m.space", power: AdminRooms.bothAdmin)
        try await AdminRooms.join(harness, Self.otherSpace, type: "m.space", power: AdminRooms.bothAdmin)
        try await AdminRooms.join(harness, Self.room)
        try await AdminRooms.join(harness, AdminHarness.other, type: "m.space")

        // Act
        let itself = try await Self.place(Self.space, in: Self.space, harness)
        let notASpace = try await Self.place(Self.otherSpace, in: Self.room, harness)
        let belowLevel = try await Self.place(Self.room, in: AdminHarness.other, harness)

        // Assert
        #expect(itself == .refused(.spaceInItself))
        #expect(notASpace == .refused(.notASpace))
        guard case .refused(.belowChildLevel(.belowLevel(let required))) = belowLevel else {
            Issue.record("the placement below the level was \(belowLevel)")
            return
        }
        #expect(required.level == 50)
    }

    /// A room that already names another space as its canonical parent gets a parent event that is not canonical.
    @Test func secondPlacementNeverWritesASecondCanonicalParent() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let claim = try AdminRooms.state("m.space.parent", Self.otherSpace.rawValue, #"{"via":["example.org"],"canonical":true}"#, in: Self.room)
        try await AdminRooms.join(harness, Self.space, type: "m.space", power: AdminRooms.bothAdmin)
        try await AdminRooms.join(harness, Self.room, power: AdminRooms.bothAdmin, extra: [claim])

        // Act
        let decision = try await Self.place(Self.room, in: Self.space, harness)

        // Assert
        guard case .plan(let plan) = decision else {
            Issue.record("the placement was refused: \(decision)")
            return
        }
        #expect(plan.parent == .written(.secondary))
        #expect(plan.edits.last == .spaceParent(child: Self.room, parent: Self.space, .set(try SpaceParentFields(via: [Self.own], canonical: .secondary))))
    }

    /// Taking a room out writes `{}` to the space's child event and to the room's parent event naming the space when
    /// the room holds one; a room without one gets only the child removal.
    @Test func removingClearsTheChildAndTheStoredParent() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let claim = try AdminRooms.state("m.space.parent", Self.space.rawValue, #"{"via":["example.org"],"canonical":true}"#, in: Self.room)
        try await AdminRooms.join(harness, Self.space, type: "m.space", power: AdminRooms.bothAdmin)
        try await AdminRooms.join(harness, Self.room, power: AdminRooms.bothAdmin, extra: [claim])
        try await AdminRooms.join(harness, AdminHarness.other, power: AdminRooms.bothAdmin)

        // Act
        let withParent = try await Self.remove(Self.room, from: Self.space, harness)
        let withoutParent = try await Self.remove(AdminHarness.other, from: Self.space, harness)

        // Assert
        #expect(
            withParent
                == .plan(
                    SpacePlacementPlan(
                        edits: [.spaceChild(space: Self.space, child: Self.room, .remove), .spaceParent(child: Self.room, parent: Self.space, .remove)],
                        parent: .removed)))
        #expect(
            withoutParent
                == .plan(SpacePlacementPlan(edits: [.spaceChild(space: Self.space, child: AdminHarness.other, .remove)], parent: .notWritten(.noneStored))))
    }

    /// An account below the space's `m.space.child` level is refused taking a room out, though it may change the room's
    /// own parent event: nothing is planned.
    @Test func removingBelowTheSpacesChildLevelIsRefusedBeforeQueueing() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let listed = try AdminRooms.state("m.space.child", Self.room.rawValue, #"{"via":["example.org"]}"#, in: Self.space)
        let claim = try AdminRooms.state("m.space.parent", Self.space.rawValue, #"{"via":["example.org"],"canonical":true}"#, in: Self.room)
        try await AdminRooms.join(harness, Self.space, type: "m.space", extra: [listed])
        try await AdminRooms.join(harness, Self.room, power: AdminRooms.bothAdmin, extra: [claim])

        // Act
        let decision = try await Self.remove(Self.room, from: Self.space, harness)

        // Assert
        guard case .refused(.belowChildLevel(.belowLevel(let required))) = decision else {
            Issue.record("the removal below the level was \(decision)")
            return
        }
        #expect(required.level == 50)
    }
}
