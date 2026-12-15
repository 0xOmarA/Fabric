import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The order in which gap fills start (PN 1.7.7, DC 7.4, PN-S48): PN's work rows rank their intents for the intent
/// engine by `GapPriority` first and by the age of the gap's work second, so a two-member room's fill starts
/// before group rooms' fills created earlier and a deep walk waits for every other gap's first pages.
@Suite(.scratchDirectory)
struct GapFillOrderTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// A third member, making a group room.
    static let bob = try! UserId("@bob:example.org")

    /// Four rooms get gap work in the order deep walk, early group, pair, late group; the fill order is the pair,
    /// then the groups oldest first, then the deep walk.
    @Test func fillOrderGoesByPriorityThenByAgeOfTheWork() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let deepRoom = try RoomId("!deep:example.org")
        let early = try RoomId("!early:example.org")
        let pair = try RoomId("!pair:example.org")
        let late = try RoomId("!late:example.org")
        let rooms = [(deepRoom, [Self.alice, Self.bob]), (early, [Self.alice, Self.bob]), (pair, [Self.alice]), (late, [Self.alice, Self.bob])]
        for (index, (room, members)) in rooms.enumerated() {
            try await fixture.createRoom(room, members: members)
            try await fixture.sync(room, [.text("$newest-\(index)", from: Self.alice, "newest")], limited: true, origin: LedgerOrigins.live())
        }
        let deepGap = try #require(try await fixture.gaps(deepRoom).first)
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestWorkPriority.ofGap, Parameters(GapPriority.deep, deepGap), effect: .bookkeeping)
        }
        let rows = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        var expected: [IntentID] = []
        for room in [pair, early, late, deepRoom] {
            let gap = try #require(try await fixture.gaps(room).first)
            expected.append(try #require(rows.first { $0.gap == gap }).intent)
        }

        // Act
        let order = try await fixture.read { snapshot throws(StoreFailure) in try LedgerGapFillWorkSource().fillOrder(in: snapshot) }
        let scheduled = try await fixture.read { snapshot throws(StoreFailure) in try LedgerGapFillWorkSource.scheduledGaps(in: snapshot) }
        let deep = try #require(rows.first { $0.gap == deepGap })
        let batch = try await fixture.read { snapshot throws(StoreFailure) in try LedgerGapFillWorkSource().assignment(for: deep.intent, in: snapshot) }

        // Assert
        #expect(rows.map(\.priority).sorted() == [.twoMemberRoom, .other, .other, .deep])
        #expect(order == expected)
        #expect(scheduled == Set(rows.map(\.gap)))
        #expect(batch == .assigned(gap: deepGap, priority: .deep, batch: .deep))
        await fixture.release()
    }
}
