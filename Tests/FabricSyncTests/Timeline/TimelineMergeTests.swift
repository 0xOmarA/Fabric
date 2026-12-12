import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Scripted cases of `TimelineMerge.apply` (DC 7.3), each a regression test of a failure mode or a worked case
/// of the design, checked against the scripted server's order.
@Suite(.serialized, .scratchDirectory)
struct TimelineMergeTests {
    /// C45: sync [D,E,F]; an empty sync with a new `prev_batch`; `/messages` from the gap returns [A..F]; the
    /// stored order is A..F, every event once, A, B and C are the only new placements, and the gap stays older
    /// than A with the page's `end`.
    @Test func overlappingPaginationProducesAtoF() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let server = try ServerRoom(tag: "c45", head: 7)
        let first = try server.sync(since: nil, limit: 3, epoch: 1)
        let empty = try server.sync(since: 7, limit: 3, epoch: 1)
        let page = try server.backwardPage(from: 4, to: nil, size: 3, overlap: 3)

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(server.room, &txn)
            _ = try TimelineFixture.applySync(first, &txn)
            let quiet = try TimelineFixture.applySync(empty, &txn)
            let before = try ShapeReader.read(server.room, tag: server.tag, txn)
            guard let gap = before.gaps.first else {
                throw Fixture.failure("no gap after the limited sync")
            }
            let filled = try TimelineFixture.applyPage(page, into: gap.id, .backward, &txn)
            return CaseResult(
                reports: [quiet, filled], before: before.shape, after: try ShapeReader.read(server.room, tag: server.tag, txn).shape)
        }

        // Assert
        #expect(page.indexes == [1, 2, 3, 4, 5, 6])
        #expect(result.before.main == [.gap(ShapeGap(backward: 4, forward: nil, cause: .limitedSync)), .event(4), .event(5), .event(6)])
        #expect(result.reports[0].gapsPlaced.isEmpty)
        #expect(result.reports[0].liveEnd == .continued(.continuous(epoch: 1)))
        #expect(result.after.main == [.gap(ShapeGap(backward: 1, forward: nil, cause: .limitedSync))] + (1...6).map(ShapeItem.event))
        #expect(result.reports[1].placedInMain.map(\.route) == [.inserted, .inserted, .inserted])
        #expect(result.reports[1].placedInMain.count == 3)
        #expect(result.after.islands.isEmpty)
    }

    /// A backward page that holds the room's `m.room.create` and still carries an `end`, as tuwunel and Synapse send
    /// it: the gap above the creation becomes the room's start at once, with no request left to find an empty page,
    /// so a reader at the start reads "start of conversation", never "loading" (the page back across the app's
    /// take-over, 2026-11-15).
    @Test func backwardPageHoldingTheRoomsCreationEndsHistoryDespiteItsEndToken() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let server = try ServerRoom(tag: "creation-end", head: 5)
        let first = try server.sync(since: nil, limit: 2, epoch: 1)
        let page = try server.backwardPage(from: 3, to: nil, size: 10, endWithCreation: true)

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(server.room, &txn)
            _ = try TimelineFixture.applySync(first, &txn)
            let before = try ShapeReader.read(server.room, tag: server.tag, txn)
            guard let gap = before.gaps.first else {
                throw Fixture.failure("no gap after the limited sync")
            }
            let filled = try TimelineFixture.applyPage(page, into: gap.id, .backward, &txn)
            return CaseResult(reports: [filled], before: before.shape, after: try ShapeReader.read(server.room, tag: server.tag, txn).shape)
        }

        // Assert
        #expect(page.indexes == [0, 1, 2])
        #expect(result.before.main == [.gap(ShapeGap(backward: 3, forward: nil, cause: .limitedSync)), .event(3), .event(4)])
        #expect(result.after.main == [.boundary(.roomStart)] + (0...4).map(ShapeItem.event))
        #expect(result.after.islands.isEmpty)
    }

    /// A first sync that delivers a room from its `m.room.create` on, with a `prev_batch` as tuwunel sends it: main
    /// starts at the room's start, with no gap before the creation for a reader at the start to fetch an empty page
    /// through (the page back across the app's take-over answered `loading` at that gap, 2026-11-15).
    @Test func firstSyncFromTheRoomsCreationStartsAtTheRoomStartDespiteItsPrevBatch() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let server = try ServerRoom(tag: "creation-sync", head: 4)
        let first = try server.sync(since: nil, limit: 10, epoch: 1)

        // Act
        let shape = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(server.room, &txn)
            _ = try TimelineFixture.applySync(first, &txn)
            return try ShapeReader.read(server.room, tag: server.tag, txn).shape
        }

        // Assert
        #expect(first.edges.prevBatch != nil)
        #expect(shape.main == [.boundary(.roomStart)] + (0...3).map(ShapeItem.event))
        #expect(shape.islands.isEmpty)
    }

    /// An initial skeleton brings just the latest message. A bootstrap chunk can prove the start, even if
    /// both replies carry backward tokens. A chunk short of creation must leave the older gap fetchable.
    @Test(arguments: [false, true])
    func bootstrapExtendingTheSkeletonEndsOnlyAtCreation(complete: Bool) async throws {
        let fixture = try await TimelineFixture.make()
        let server = try ServerRoom(tag: "skeleton-start", head: 10)
        let skeleton = try server.sync(since: nil, limit: 1, epoch: 1)
        let snapshot = try server.sync(since: nil, limit: complete ? 20 : 9, epoch: 1)
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(server.room, &txn)
            _ = try TimelineFixture.applySync(skeleton, &txn)
            let before = try ShapeReader.read(server.room, tag: server.tag, txn)
            let merged = try TimelineFixture.applySync(snapshot, &txn)
            let after = try ShapeReader.read(server.room, tag: server.tag, txn)
            let replay = try TimelineFixture.applySync(snapshot, &txn)
            let repeated = try ShapeReader.read(server.room, tag: server.tag, txn)
            return (before: before.shape, merged: merged, after: after.shape, replay: replay, repeated: repeated.shape)
        }
        let gap = ShapeItem.gap(ShapeGap(backward: 9, forward: nil, cause: .limitedSync))
        #expect(result.before.main == [gap, .event(9)])
        let events = ((complete ? 0 : 1)...9).map(ShapeItem.event)
        #expect(result.after.main == [complete ? .boundary(.roomStart) : gap] + events)
        #expect(result.merged.gapsClosed.count == (complete ? 1 : 0))
        #expect(result.replay.gapsClosed.isEmpty)
        #expect(result.repeated == result.after)
    }

    /// The catch-up of 2026-11-15 in forced order: a first sync from the room's creation (the room start, no gap above
    /// it), 500 messages missed, a catch-up sync of the 50 newest, then the gap filled backward page by page, with and
    /// without the `to` bound, the creation's page with and without an `end`, in small and full pages. Neither
    /// room-start rule ends history early or drops the gap: every case ends with the server's whole order under the
    /// room start, and no gap.
    @Test func catchUpAfterAFirstSyncFromTheCreationFillsToTheServersWholeOrder() async throws {
        for bounded in [true, false] {
            for endWithCreation in [true, false] {
                for size in [7, 50] {
                    // Arrange
                    let fixture = try await TimelineFixture.make()
                    var server = try ServerRoom(tag: "catch-up-\(bounded)-\(endWithCreation)-\(size)", head: 12)
                    let first = try server.sync(since: nil, limit: 50, epoch: 1)
                    server.head = 512
                    let catchUp = try server.sync(since: 12, limit: 50, epoch: 1)
                    let scripted = server

                    // Act
                    let result = try await fixture.write { txn throws(StoreFailure) in
                        try TimelineFixture.createRoom(scripted.room, &txn)
                        _ = try TimelineFixture.applySync(first, &txn)
                        _ = try TimelineFixture.applySync(catchUp, &txn)
                        let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn)
                        var pages = 0
                        while let gap = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).gaps.first, pages < 200 {
                            let page = try Fixture.make {
                                try scripted.backwardPage(
                                    from: gap.gap.backward ?? 0, to: bounded ? gap.gap.forward : nil, size: size, endWithCreation: endWithCreation)
                            }
                            _ = try TimelineFixture.applyPage(page, into: gap.id, .backward, &txn)
                            pages += 1
                        }
                        return CaseResult(reports: [], before: before.shape, after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
                    }

                    // Assert
                    #expect(result.before.main.first == .boundary(.roomStart))
                    #expect(result.before.main.filter { if case .gap = $0 { true } else { false } }.count == 1)
                    #expect(result.after.main == [.boundary(.roomStart)] + (0..<512).map(ShapeItem.event), "bounded \(bounded), end \(endWithCreation), size \(size)")
                    #expect(result.after.islands.isEmpty)
                }
            }
        }
    }

    /// C21 unit variant: a proxy rewrites `limited: true` to `false` on a sync that skipped 30 events (limit 10,
    /// 10 events delivered); the batch proves nothing, a `suspectedSkip` gap is recorded after the old live end,
    /// and two `to`-bounded pages recover exactly the 30 skipped events, closing the gap.
    @Test func limitedRewrittenFalseStillRecordsGapAndRecovers30() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "c21", head: 51)
        let initial = try server.sync(since: nil, limit: 60, epoch: 1)
        server.head = 91
        let rewritten = try server.sync(since: 51, limit: 10, epoch: 1, fault: .rewrittenFalse)
        let newer = try server.backwardPage(from: 81, to: 51, size: 20)
        let older = try server.backwardPage(from: 61, to: 51, size: 20)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            let skipped = try TimelineFixture.applySync(rewritten, &txn)
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn)
            guard let gap = before.gaps.last else {
                throw Fixture.failure("no gap after the rewritten sync")
            }
            let first = try TimelineFixture.applyPage(newer, into: gap.id, .backward, &txn)
            let second = try TimelineFixture.applyPage(older, into: gap.id, .backward, &txn)
            return CaseResult(
                reports: [skipped, first, second], before: before.shape,
                after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape, gaps: [gap.id])
        }

        // Assert
        #expect(rewritten.edges.limited == .notLimited)
        #expect(rewritten.indexes == Array(81...90))
        #expect(result.reports[0].liveEnd == .broken(.continuous(epoch: 1)))
        #expect(result.before.main.suffix(11) == [.gap(ShapeGap(backward: 81, forward: 51, cause: .suspectedSkip))] + (81...90).map(ShapeItem.event))
        #expect(result.reports[1].placedInMain.count + result.reports[2].placedInMain.count == 30)
        #expect(result.reports[2].gapsClosed == result.gaps)
        #expect(result.after.main.compactMap(\.event) == Array(0...90))
        #expect(result.after.main.dropFirst().allSatisfy { $0.gap == nil })
    }

    /// C21: a limited sync that holds only Fabric's own event, already stored by the send path but not placed,
    /// is no overlap: the gap after the old live end is recorded and kept, and the own event is placed in main
    /// once, after it.
    @Test func ownEventAfterGapDoesNotCloseGap() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "own", head: 6)
        let initial = try server.sync(since: nil, limit: 10, epoch: 1)
        server.head = 26
        let ownOnly = try server.sync(since: 6, limit: 1, epoch: 1)
        let own = try server.event(25)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            try OwnEcho.store(own, in: scripted.room, &txn)
            let report = try TimelineFixture.applySync(ownOnly, &txn)
            return CaseResult(reports: [report], before: TimelineShape(sequences: []), after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }

        // Assert
        #expect(ownOnly.indexes == [25])
        #expect(result.after.main.suffix(3) == [.event(5), .gap(ShapeGap(backward: 25, forward: 6, cause: .limitedSync)), .event(25)])
        #expect(result.reports[0].placedInMain.count == 1)
        #expect(result.reports[0].gapsPlaced.count == 1)
        #expect(result.reports[0].liveEnd == .broken(.continuous(epoch: 1)))
    }

    /// R1-IC-01 base: whichever writer places an event in main (a sync, a page, a page that joins an island),
    /// it is reported in `placedInMain` exactly once over the store's life; island placements and re-deliveries
    /// report nothing for main.
    @Test func placementIsReportedOncePerEvent() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        let server = try ServerRoom(tag: "once", head: 20)
        let sync = try server.sync(since: nil, limit: 5, epoch: 1)
        let island = try server.context(around: 10, before: 2, after: 2)
        let pages = [
            try server.backwardPage(from: 15, to: nil, size: 2), try server.backwardPage(from: 13, to: nil, size: 3),
            try server.backwardPage(from: 8, to: nil, size: 2),
        ]
        let redelivery = try server.context(around: 7, before: 1, after: 2)

        // Act
        let reports = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(server.room, &txn)
            var reports = [try TimelineFixture.applySync(sync, &txn), try TimelineFixture.applyContext(island, &txn)]
            for page in pages {
                guard let gap = try ShapeReader.read(server.room, tag: server.tag, txn).gaps.first(where: { $0.sequence == 0 }) else {
                    throw Fixture.failure("main has no gap")
                }
                reports.append(try TimelineFixture.applyPage(page, into: gap.id, .backward, &txn))
            }
            reports.append(try TimelineFixture.applyContext(redelivery, &txn))
            reports.append(try TimelineFixture.applySync(sync, &txn))
            return reports
        }

        // Assert
        let placed = reports.flatMap(\.placedInMain)
        #expect(Set(placed.map(\.event)).count == placed.count)
        #expect(placed.count == 14)
        #expect(reports[0].placedInMain.count == 5)
        #expect(reports[1].placedInMain.isEmpty)
        #expect(reports[1].placedInIslands.count == 5)
        #expect(reports[3].placedInMain.filter { $0.route == .foldedFromIsland }.count == 5)
        #expect(reports[5].placedInMain.isEmpty)
        #expect(reports[6].placedInMain.isEmpty)
    }

    /// The worked case of R2-INTEGRITY-01 (DC 7.3): main ends at F, continuous; a permalink opened while the
    /// sync was computing made island [gap, E1..K, gap]; the limited sync [D1..D5, E1..K, L] splices the island
    /// after F, places D1..D5 before E1 and L after K, deletes the island's newer gap, and gives the island's
    /// older gap the request's `since`; every event from D1 to L is a first placement in main, and the next
    /// batch [M] is appended after L.
    @Test func syncSplicesIslandOpenedWhileItWasComputed() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "r2", head: 10)
        let initial = try server.sync(since: nil, limit: 20, epoch: 1)
        server.head = 29
        let limited = try server.sync(since: 10, limit: 17, epoch: 1)
        server.head = 30
        let permalink = try server.context(around: 25, before: 8, after: 2)
        let next = try server.sync(since: 29, limit: 17, epoch: 1)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            _ = try TimelineFixture.applyContext(permalink, &txn)
            let spliced = try TimelineFixture.applySync(limited, &txn)
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape
            let appended = try TimelineFixture.applySync(next, &txn)
            return CaseResult(reports: [spliced, appended], before: before, after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }

        // Assert
        #expect(permalink.indexes == Array(17...27))
        #expect(limited.indexes == Array(12...28))
        #expect(result.before.islands.isEmpty)
        #expect(result.before.main.suffix(19) == [.event(9), .gap(ShapeGap(backward: 17, forward: 10, cause: .limitedSync))] + (12...28).map(ShapeItem.event))
        #expect(result.reports[0].placedInMain.map(\.route).filter { $0 == .foldedFromIsland }.count == 11)
        #expect(result.reports[0].placedInMain.count == 17)
        #expect(result.reports[0].gapsClosed.count == 1)
        #expect(result.reports[0].liveEnd == .broken(.continuous(epoch: 1)))
        #expect(result.reports[1].liveEnd == .continued(.continuous(epoch: 1)))
        #expect(result.after.main.last == .event(29))
    }

    /// DC 7.3 coalescing: a permalink fetched after a sync response was built leaves an island gap after main's
    /// newest event once the response splices it; the next unproven batch's live-end gap would sit beside that
    /// gap, so it is never created: the existing row keeps its ID and takes the new `prev_batch`.
    @Test func gapBesideAnExistingGapIsNeverCreated() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "beside", head: 5)
        let initial = try server.sync(since: nil, limit: 10, epoch: 1)
        server.head = 19
        let overtaken = try server.sync(since: 5, limit: 3, epoch: 1)
        server.head = 20
        let permalink = try server.context(around: 18, before: 1, after: 1)
        server.head = 30
        let later = try server.sync(since: 20, limit: 3, epoch: 1)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            _ = try TimelineFixture.applyContext(permalink, &txn)
            _ = try TimelineFixture.applySync(overtaken, &txn)
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn)
            let report = try TimelineFixture.applySync(later, &txn)
            let after = try ShapeReader.read(scripted.room, tag: scripted.tag, txn)
            return CaseResult(
                reports: [report], before: before.shape, after: after.shape,
                gaps: [before.gaps.last?.id, after.gaps.last?.id].compactMap { $0 })
        }

        // Assert
        #expect(result.before.main.suffix(4) == [.event(17), .event(18), .event(19), .gap(ShapeGap(backward: nil, forward: 20, cause: .islandEdge))])
        #expect(result.reports[0].gapsPlaced.isEmpty)
        #expect(result.after.main.suffix(5) == [.event(19), .gap(ShapeGap(backward: 27, forward: 20, cause: .limitedSync)), .event(27), .event(28), .event(29)])
        #expect(result.gaps.count == 2)
        #expect(result.gaps.first == result.gaps.last)
    }
}

/// Live-end batches that repeat an event the stream already delivered (DC 7.3 step 2; the `hostile` profile of the
/// fault-matrix sweep, PLAN W13.1).
extension TimelineMergeTests {
    /// Main holds 0..5 from the stream; the next batch carries the new 6, 7 and 8 and then repeats 5 at its end, as
    /// a hostile server does. Event 5 is already preceded by event 4 in main, so nothing can go before it: 6, 7 and 8
    /// are placed after main's last item, in server order, each once, and 5 keeps its slot. Placed before 5 they would
    /// sit below every horizon set after it and never notify.
    @Test func repeatedEventAtTheEndOfALiveBatchLeavesNewEventsAtTheLiveEnd() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "repeat", head: 6)
        let initial = try server.sync(since: nil, limit: 10, epoch: 1)
        server.head = 9
        let next = try server.sync(since: 6, limit: 10, epoch: 1)
        let repeated = try ServerOrderedBatch(
            room: next.batch.room, events: next.batch.events + [try server.event(5)], arrival: .liveSync, edges: next.batch.edges)
        let hostile = SyncResponse(batch: repeated, edges: next.edges, indexes: next.indexes + [5], nextBatch: next.nextBatch)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            let report = try TimelineFixture.applySync(hostile, &txn)
            return CaseResult(reports: [report], before: TimelineShape(sequences: []), after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }

        // Assert
        #expect(hostile.indexes == [6, 7, 8, 5])
        #expect(result.after.main.compactMap(\.event) == Array(0...8))
        #expect(result.reports[0].placedInMain.map(\.route) == [.inserted, .inserted, .inserted])
        #expect(result.reports[0].liveEnd == .continued(.continuous(epoch: 1)))
        #expect(result.after.islands.isEmpty)
    }

    /// Main holds 0..5; the next batch repeats 3 and 4, carries the new 6 and 7 and then repeats 5, as a hostile
    /// server's bootstrap chunk of the room's latest events does. The run's older neighbour 4 is followed in main by
    /// 5, which the batch repeats after the run, so the run goes after 5, at the live end: placed right after 4 it
    /// would sit below 5, the room's latest event, and the room would never preview or notify it.
    @Test func newEventsBetweenAKnownEventAndARepeatedLaterOneGoAfterTheRepeat() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "repeat-after", head: 6)
        let initial = try server.sync(since: nil, limit: 10, epoch: 1)
        server.head = 8
        let next = try server.sync(since: 6, limit: 10, epoch: 1)
        let repeated = try ServerOrderedBatch(
            room: next.batch.room, events: [try server.event(3), try server.event(4)] + next.batch.events + [try server.event(5)],
            arrival: .liveSync, edges: next.batch.edges)
        let hostile = SyncResponse(batch: repeated, edges: next.edges, indexes: [3, 4] + next.indexes + [5], nextBatch: next.nextBatch)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape
            let report = try TimelineFixture.applySync(hostile, &txn)
            return CaseResult(reports: [report], before: before, after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }

        // Assert
        #expect(hostile.indexes == [3, 4, 6, 7, 5])
        #expect(result.after.main.compactMap(\.event) == Array(0...7))
        #expect(result.reports[0].placedInMain.map(\.route) == [.inserted, .inserted])
        #expect(result.reports[0].liveEnd == .continued(.continuous(epoch: 1)))
        #expect(result.after.main.filter { $0.gap != nil }.count == result.before.main.filter { $0.gap != nil }.count)
    }

    /// Main holds 0..5; a limited batch carries the new 17, 18 and 19 and then repeats 5. The repeat is no overlap: the
    /// batch's run has no older known neighbour, so the repeat is left out, the batch records its gap after 5, and
    /// 17..19 follow that gap. Counted as the batch's overlap, the repeat would hide the 11 events the server skipped.
    @Test func limitedBatchThatOnlyRepeatsAnOldEventKeepsItsGap() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "repeat-limited", head: 6)
        let initial = try server.sync(since: nil, limit: 10, epoch: 1)
        server.head = 20
        let limited = try server.sync(since: 6, limit: 3, epoch: 1)
        let repeated = try ServerOrderedBatch(
            room: limited.batch.room, events: limited.batch.events + [try server.event(5)], arrival: .liveSync, edges: limited.batch.edges)
        let hostile = SyncResponse(batch: repeated, edges: limited.edges, indexes: limited.indexes + [5], nextBatch: limited.nextBatch)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape
            let report = try TimelineFixture.applySync(hostile, &txn)
            return CaseResult(reports: [report], before: before, after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }
        let afterFive = result.after.main.drop { $0.event != 5 }.dropFirst()

        // Assert
        #expect(hostile.indexes == [17, 18, 19, 5])
        #expect(result.after.main.compactMap(\.event) == Array(0...5) + [17, 18, 19])
        #expect(afterFive.first?.gap != nil)
        #expect(afterFive.dropFirst().compactMap(\.event) == [17, 18, 19])
    }

    /// The boundary of the rule above: main is 0..5, a gap, 17..19 after a limited sync; the next limited batch
    /// [15..20] puts 15 and 16 before 17, which a gap precedes in main, so they fill it there and the gap closes,
    /// while 20 goes after 19.
    @Test func unknownRunBeforeAKnownEventFillsTheGapBeforeIt() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "fill", head: 6)
        let initial = try server.sync(since: nil, limit: 10, epoch: 1)
        server.head = 20
        let limited = try server.sync(since: 6, limit: 3, epoch: 1)
        server.head = 21
        let overlapping = try server.sync(since: 6, limit: 6, epoch: 1)
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            _ = try TimelineFixture.applySync(limited, &txn)
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape
            let report = try TimelineFixture.applySync(overlapping, &txn)
            return CaseResult(reports: [report], before: before, after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }

        // Assert
        #expect(overlapping.indexes == Array(15...20))
        #expect(result.before.main.compactMap(\.event) == Array(0...5) + [17, 18, 19])
        #expect(result.before.main.contains { $0.gap != nil })
        #expect(result.after.main.compactMap(\.event) == Array(0...5) + Array(15...20))
        #expect(result.reports[0].placedInMain.count == 3)
    }
}

/// A bootstrap chunk answered after an Unblock (DC 7.3 step 2, 9.9 "Ignored users"): the stream delivered 0..9 without
/// 5 and 7, which `ServerRoom.other` sent while the account ignored them; the account stopped ignoring them; the room's
/// snapshot, computed after that, carries 0..9 and is merged at the live end by overlap, as the bootstrap job merges it.
extension TimelineMergeTests {
    /// What the store knows of `ServerRoom.other` when the snapshot lands.
    enum OtherSenderRecord: String, CaseIterable, Sendable {
        /// Unignored after they sent 5 and 7: both were withheld from the stream.
        case unignoredAfterTheyWrote
        /// Never ignored here, so the stream had no reason to leave 5 and 7 out: a hostile repeat.
        case neverIgnored
        /// Unignored by a response whose `Date` names a second before the one they sent 5 and 7 in: the stream would
        /// have delivered them, so this too is a hostile repeat.
        case unignoredBeforeTheyWrote
    }

    /// With the sender unignored after they wrote, 5 and 7 go right before 6 and 8, where the server's order puts them,
    /// each once; the stream's events keep their slots. Otherwise the repeat rule stands: the stream delivered 6, 8 and
    /// 9 after 4 with nothing between, so the unknown 5 and 7 go after 9, at the live end.
    @Test(arguments: OtherSenderRecord.allCases) func snapshotAfterAnUnblockPlacesWithheldMessagesInServerOrder(record: OtherSenderRecord) async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "unignored-\(record.rawValue)", head: 10)
        server.otherSender = [5, 7]
        let snapshot = try server.sync(since: nil, limit: 20, epoch: 1, arrival: .snapshot)
        let withheld = server.otherSender
        let delivered = zip(snapshot.indexes, snapshot.batch.events).filter { !withheld.contains($0.0) }
        let streamed = SyncResponse(
            batch: try ServerOrderedBatch(room: server.room, events: delivered.map(\.1), arrival: .liveSync, edges: snapshot.batch.edges),
            edges: snapshot.edges, indexes: delivered.map(\.0), nextBatch: snapshot.nextBatch)
        let unignoredAt: Int64? =
            switch record {
            case .unignoredAfterTheyWrote: try server.event(9).originTimestamp.milliseconds + 1_000
            case .neverIgnored: nil
            case .unignoredBeforeTheyWrote: try server.event(5).originTimestamp.milliseconds - 2_000
            }
        let scripted = server

        // Act
        let result = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(streamed, &txn)
            if let unignoredAt {
                try UnignoredSenders.record(try txn.intern(ServerRoom.other), before: .known(ServerInstant(milliseconds: unignoredAt)), in: &txn)
            }
            let before = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape
            let report = try TimelineFixture.apply(snapshot.batch, at: .liveEnd, evidence: .none, &txn)
            return CaseResult(reports: [report], before: before, after: try ShapeReader.read(scripted.room, tag: scripted.tag, txn).shape)
        }

        // Assert
        #expect(streamed.indexes == [0, 1, 2, 3, 4, 6, 8, 9])
        #expect(result.before.main.compactMap(\.event) == [0, 1, 2, 3, 4, 6, 8, 9])
        switch record {
        case .unignoredAfterTheyWrote:
            #expect(result.after.main.compactMap(\.event) == Array(0...9))
        case .neverIgnored, .unignoredBeforeTheyWrote:
            #expect(result.after.main.compactMap(\.event) == [0, 1, 2, 3, 4, 6, 8, 9, 5, 7])
        }
        #expect(result.reports[0].placedInMain.count == 2)
        #expect(result.after.main.filter { $0.gap != nil }.count == result.before.main.filter { $0.gap != nil }.count)
        #expect(result.after.islands.isEmpty)
    }
}

/// What a scripted case returns from its transaction.
struct CaseResult: Sendable {
    /// The merge reports, in order.
    let reports: [MergeReport]
    /// The shape at the case's midpoint.
    let before: TimelineShape
    /// The final shape.
    let after: TimelineShape
    /// Gap IDs the case names.
    var gaps: [GapID] = []
}

/// Stores an own event the way the send path does before the server echoes it: the `event` row and the
/// `event_txn` link, no timeline item (DC 12.6).
enum OwnEcho {
    /// Stores `event` as sent in `room`.
    static func store(_ event: BatchEvent, in room: RoomId, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        let reference = try txn.intern(event.id, receivedIn: roomNid)
        let sender = try txn.intern(event.sender)
        try txn.execute(
            SeedEventInsert.event, Parameters(reference.nid, roomNid, sender, event.originTimestamp.milliseconds, event.raw, Int64(event.raw.count)),
            effect: .bookkeeping)
        try txn.execute(OwnEchoLink.insert, Parameters("txn-\(event.id.rawValue)", reference.nid), effect: .bookkeeping)
    }
}

/// Links a transaction ID to an own event.
enum OwnEchoLink: StoreStatement {
    /// The insert.
    case insert

    /// Transaction ID and event.
    typealias Bindings = Parameters<String, EventNid>

    /// The SQL.
    var sql: StaticString { "INSERT INTO event_txn (txn_id, event_nid, intent_id) VALUES (?1, ?2, NULL)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
