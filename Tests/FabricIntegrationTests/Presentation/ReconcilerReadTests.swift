import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// What a reconciler pass reads (PN 1.8.3 step 2; BB 9.1, BB-A22): the live rows' headers, then the payloads of the
/// planned adds alone, each only at the revision the live read saw. A pass over hundreds of pending rows opens at
/// most `ReconcilerPlan.addLimit` payloads, and a decision committed between the two reads leaves its row to the
/// next pass.
@Suite(.scratchDirectory, .scenarioAudit)
struct ReconcilerReadTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")

    /// With 200 pending first presents, a pass opens the 64 payloads it adds and no other, and asks for the next
    /// pass at once.
    @Test func passOverManyPendingRowsOpensOnlyThePayloadsItAdds() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        for batch in 0..<4 {
            try await fixture.sync(Self.room, (0..<50).map { .text("$b\(batch)m\($0)", from: Self.bob, "message \($0)") })
        }
        let before = fixture.readerKeys.readCount

        // Act
        let outcome = try await fixture.reconciler.pass()
        let opened = fixture.readerKeys.readCount - before

        // Assert
        #expect(outcome.added.count == ReconcilerPlan.addLimit)
        #expect(opened == ReconcilerPlan.addLimit)
        #expect(outcome.next == .immediately)
        #expect(try fixture.center.state().delivered.count == ReconcilerPlan.addLimit)
        await fixture.release()
    }

    /// With 300 notifications delivered and recorded, a pass that has nothing to add opens no payload.
    @Test func passOverDeliveredRowsOpensNoPayload() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        for batch in 0..<6 {
            try await fixture.sync(Self.room, (0..<50).map { .text("$d\(batch)m\($0)", from: Self.bob, "message \($0)") })
        }
        while try await fixture.reconciler.pass().next == .immediately {}
        let before = fixture.readerKeys.readCount

        // Act
        let outcome = try await fixture.reconciler.pass()
        let opened = fixture.readerKeys.readCount - before

        // Assert
        #expect(try fixture.center.state().delivered.count == 300)
        #expect(outcome.added.isEmpty)
        #expect(outcome.recorded == 0)
        #expect(opened == 0)
        await fixture.release()
    }

    /// A first present withdrawn after the pass read the live rows and before it read the payloads (the permission
    /// read sits between them) is not added; the pass asks for the next one at once, which neither adds nor removes
    /// it.
    @Test func rowWithdrawnBetweenTheLiveReadAndThePayloadReadIsNotAdded() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let hold = await fixture.presenter.holdNextAuthorizationRead()

        // Act
        async let racing = fixture.reconciler.pass()
        await hold.reached()
        try await fixture.receipt(Self.room, at: try EventId("$m1"))
        hold.release()
        let raced = try await racing
        let followUp = try await fixture.reconciler.pass()
        let state = try fixture.center.state()

        // Assert
        #expect(raced.plan?.adds.map(\.revision.identifier) == [identifier])
        #expect(raced.added.isEmpty)
        #expect(raced.next == .immediately)
        #expect(followUp.added.isEmpty)
        #expect(followUp.plan?.removals.isEmpty == true)
        #expect(state.adds(of: identifier).isEmpty)
        #expect(try await fixture.row(identifier)?.state == .withdrawn)
        await fixture.release()
    }

    /// A first present updated (edited) between the two reads is not added at the revision the live read saw; the
    /// next pass adds the edited revision once, with the present's sound and `.active`: the OS was never given the
    /// present, so the edit is the user's one alert (PN 1.8.2). The reconciler is prepared before the present is
    /// decided, so the present is this instance's own and fresh, not an inherited one added quietly.
    @Test func rowEditedBetweenTheLiveReadAndThePayloadReadIsAddedOnceAtItsNewRevision() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.reconciler.prepare()
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let hold = await fixture.presenter.holdNextAuthorizationRead()

        // Act
        async let racing = fixture.reconciler.pass()
        await hold.reached()
        try await fixture.sync(Self.room, [.edit("$e1", from: Self.bob, of: "$m1", "first, edited")])
        hold.release()
        let raced = try await racing
        let followUp = try await fixture.reconciler.pass()
        let adds = try fixture.center.state().adds(of: identifier)

        // Assert
        #expect(raced.added.isEmpty)
        #expect(raced.next == .immediately)
        #expect(followUp.added.map(\.identifier) == [identifier])
        #expect(adds.count == 1)
        #expect(adds.first?.request.content.body.contains("edited") == true)
        #expect(adds.first?.request.sound != NotificationSound.none)
        #expect(adds.first?.request.interruption == .active)
        #expect(try await fixture.row(identifier)?.revision == 2)
        #expect(try await fixture.row(identifier)?.state == .delivered)
        await fixture.release()
    }

    /// A first present edited while the pass that adds it waits on the presenter (the OS was given the first
    /// revision, the pass has not recorded it): the pass records nothing as delivered, and the next pass adds the
    /// edited revision in place, silently, instead of taking the listed identifier for an add it already recorded
    /// (CR-W7-12; PN-S9's placeholder whose key arrives while the placeholder is being added). The edit was decided
    /// before any add was recorded, so its payload keeps the present's sound; the OS was given the present, so the
    /// add is quiet whatever the payload says and nothing sounds twice. The reconciler is prepared first, so the
    /// present is its own and its first add sounds.
    @Test func firstPresentEditedWhileItsAddRunsIsUpdatedInPlaceByTheNextPass() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.reconciler.prepare()
        try await fixture.sync(Self.room, [.text("$m1", from: Self.bob, "first")])
        let identifier = try await fixture.identifier(of: try EventId("$m1"), in: Self.room)
        let hold = await fixture.presenter.holdNextAdd()

        // Act
        async let racing = fixture.reconciler.pass()
        await hold.reached()
        try await fixture.sync(Self.room, [.edit("$e1", from: Self.bob, of: "$m1", "first, edited")])
        hold.release()
        let raced = try await racing
        let between = try await fixture.row(identifier)
        let followUp = try await fixture.reconciler.pass()
        let adds = try fixture.center.state().adds(of: identifier)

        // Assert
        #expect(raced.added.map(\.identifier) == [identifier])
        #expect(raced.recorded == 0)
        #expect(raced.added.first?.sound == .standard)
        #expect(between?.state == .pending)
        #expect(between?.added?.revision == 1)
        #expect(followUp.added.map(\.identifier) == [identifier])
        #expect(adds.count == 2)
        #expect(adds.last?.request.content.body.contains("edited") == true)
        #expect(adds.last?.request.sound == NotificationSound.none)
        #expect(adds.last?.request.interruption == .passive)
        #expect(try await fixture.row(identifier)?.revision == 2)
        #expect(try await fixture.row(identifier)?.state == .delivered)
        await fixture.release()
    }
}
