import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// How far back search covers a conversation (search spec C4 and C6; `docs/research/search-coverage.md` 2.4), read from
/// the room's main timeline: the first event above the newest gap, or all of it when no gap is left.
@Suite(.scratchDirectory)
struct SearchedHistoryTests {
    /// The first event above the gap sets the date. Fails if the oldest stored event (below the gap) or the newest one
    /// were taken.
    @Test func aRoomWithAGapIsSearchedBackToTheFirstEventAboveIt() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("gappy")
        let old = TestEvent.text("old", "before the gap", at: 1_000)
        let first = TestEvent.text("first", "after the gap", at: 2_000)
        let last = TestEvent.text("last", "newest", at: 3_000)
        try await store.store([old, first, last], in: room)
        try await store.setMain([.event(old), .gap, .event(first), .event(last)], of: room)
        try await store.paged([old])

        // Act
        let reach = try await store.read { snapshot throws(StoreFailure) in try SearchedHistoryReading.of([room], in: snapshot) }

        // Assert
        #expect(reach == [room: .back(to: ServerInstant(milliseconds: 2_000))])
        await store.close()
    }

    /// A room whose oldest stored event came by sync never had older history paged in: "History not downloaded", with
    /// how far back it is searched. Fails if the arrival were not read (a paged room said "not downloaded", or this one
    /// a plain date).
    @Test func aRoomNeverPagedIsNotDownloaded() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let synced = TestIDs.room("only synced")
        let paged = TestIDs.room("paged once")
        let s1 = TestEvent.text("s1", "s1", at: 5_000)
        let s2 = TestEvent.text("s2", "s2", at: 6_000)
        let p1 = TestEvent.text("p1", "p1", at: 1_000)
        let p2 = TestEvent.text("p2", "p2", at: 6_000)
        try await store.store([s1, s2], in: synced)
        try await store.store([p1, p2], in: paged)
        try await store.setMain([.gap, .event(s1), .event(s2)], of: synced)
        try await store.setMain([.gap, .event(p1), .event(p2)], of: paged)
        try await store.paged([p1])

        // Act
        let reach = try await store.read { snapshot throws(StoreFailure) in try SearchedHistoryReading.of([synced, paged], in: snapshot) }

        // Assert
        #expect(reach == [synced: .notDownloaded(back: ServerInstant(milliseconds: 5_000)), paged: .back(to: ServerInstant(milliseconds: 1_000))])
        await store.close()
    }

    /// With several gaps, the newest one limits what is searched without anything missing. Fails if the oldest gap
    /// were used.
    @Test func theNewestGapLimitsWhenThereAreSeveral() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("two gaps")
        let a = TestEvent.text("a", "a", at: 1_000)
        let b = TestEvent.text("b", "b", at: 2_000)
        let c = TestEvent.text("c", "c", at: 3_000)
        try await store.store([a, b, c], in: room)
        try await store.setMain([.roomStart, .event(a), .gap, .event(b), .gap, .event(c)], of: room)
        try await store.paged([a])

        // Act
        let reach = try await store.read { snapshot throws(StoreFailure) in try SearchedHistoryReading.of([room], in: snapshot) }

        // Assert
        #expect(reach[room] == .back(to: ServerInstant(milliseconds: 3_000)))
        await store.close()
    }

    /// No gap and a boundary on top is all of the history, and says which end. Fails if a gapless room were given a
    /// date, or the two ends were confused.
    @Test func aRoomWithoutAGapIsAllOfIt() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let started = TestIDs.room("from the start")
        let limited = TestIDs.room("from the visibility limit")
        let one = TestEvent.text("one", "one", at: 1_000)
        let two = TestEvent.text("two", "two", at: 2_000)
        try await store.store([one], in: started)
        try await store.store([two], in: limited)
        try await store.setMain([.roomStart, .event(one)], of: started)
        try await store.setMain([.visibilityLimit, .event(two)], of: limited)

        // Act
        let reach = try await store.read { snapshot throws(StoreFailure) in try SearchedHistoryReading.of([started, limited], in: snapshot) }

        // Assert
        #expect(reach == [started: .all(.roomStart), limited: .all(.visibilityLimit)])
        await store.close()
    }

    /// A gap with no event above it, and a room this Mac never stored, search nothing. Fails if either were given a date
    /// or called complete.
    @Test func aGapWithNothingAboveItSearchesNothing() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("gap on top")
        let unknown = TestIDs.room("never seen")
        let old = TestEvent.text("old", "old", at: 1_000)
        try await store.store([old], in: room)
        try await store.setMain([.event(old), .gap], of: room)

        // Act
        let reach = try await store.read { snapshot throws(StoreFailure) in try SearchedHistoryReading.of([room, unknown], in: snapshot) }

        // Assert
        #expect(reach == [room: .nothing, unknown: .nothing])
        await store.close()
    }

    /// The read costs the same statement steps when the room's history above the gap grows from 3 events to 300
    /// (counted work, docs/TESTING.md rule 4): it seeks, it never walks the room. Fails if the newest gap were found by
    /// walking the items (SQLite's own plan without `CROSS JOIN`), or the date taken as a minimum over them.
    @Test func theReadCostsTheSameWhateverTheHistory() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("growing")
        let events = (0..<300).map { TestEvent.text("e\($0)", "e", at: Int64(1_000 + $0)) }
        try await store.store(events, in: room)
        try await store.setMain([.gap] + events.prefix(3).map(MainItem.event), of: room)
        let fewSteps = try await store.read { snapshot throws(StoreFailure) in
            let before = snapshot.statementSteps
            _ = try SearchedHistoryReading.of([room], in: snapshot)
            return snapshot.statementSteps &- before
        }
        try await store.setMain([.gap] + events.map(MainItem.event), of: room)

        // Act
        let manySteps = try await store.read { snapshot throws(StoreFailure) in
            let before = snapshot.statementSteps
            _ = try SearchedHistoryReading.of([room], in: snapshot)
            return snapshot.statementSteps &- before
        }

        // Assert
        #expect(manySteps == fewSteps)
        await store.close()
    }
}
