import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// DC 16 "Forgotten rooms": a forgotten room's history leaves in compaction chunks.
@Suite(.scratchDirectory)
struct ForgottenRoomTests {
    /// A room of 120 messages is left and forgotten next to a room of 30 that stays. The compaction run reads the
    /// forgotten room's events in chunks of at most the policy's 50 rows (production's 500 is pinned by
    /// `CompactionConstantsTests`) and deletes the messages among them (47 beside the room's three state events, then
    /// 50, then 23), then its timeline structure, keeping its state; nothing derived from its messages is left behind,
    /// and the other room is untouched.
    @Test func forgottenRoomIsDeletedInChunks() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        let kept = try RoomId("!kept:example.org")
        try await store.join(forgotten)
        try await store.join(kept)
        try await store.history(120, prefix: "x", in: forgotten)
        try await store.history(30, prefix: "k", in: kept)
        let stateBefore = try await store.count(.stateEvents, in: forgotten)
        let keptSearchBefore = try await store.count(.searchRows, in: kept)
        try await store.forget(forgotten)
        let policy = CompactionStore.policy(budget: 1 << 40)

        // Act
        let outcomes = try await store.drain(store.job(policy: policy))

        // Assert
        #expect(Array(outcomes.prefix(3)) == [.progressed(processed: 47), .progressed(processed: 50), .progressed(processed: 23)])
        #expect(try await store.count(.messages, in: forgotten) == 0)
        #expect(try await store.count(.items, in: forgotten) == 0)
        #expect(try await store.count(.sequences, in: forgotten) == 0)
        #expect(try await store.count(.searchRows, in: forgotten) == 0)
        #expect(try await store.count(.stateEvents, in: forgotten) == stateBefore)
        #expect(try await store.count(.orphanSearchRows) == 0)
        #expect(try await store.count(.orphanDerivedRows) == 0)
        #expect(try await store.count(.messages, in: kept) == 30)
        #expect(try await store.count(.searchRows, in: kept) == keptSearchBefore)
        #expect(!(try await store.read { snapshot throws(StoreFailure) in try ForgottenRoomsProbe.waiting(in: snapshot) }))
        await store.release()
    }

    /// The pending row and its settle row both go with a forgotten message. Neither keeps the
    /// event number alive, and the next room still has its journal entry.
    @Test func forgetReleasesBothJournalRowsAndTheirEvent() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!gone:example.org")
        let kept = try RoomId("!kept:example.org")
        try await store.join(room)
        try await store.join(kept)
        let event = try await store.history(1, prefix: "x", in: room)[0]
        let other = try await store.history(1, prefix: "k", in: kept)[0]
        let gone = try #require(try await store.nid(of: event))
        let stays = try #require(try await store.nid(of: other))
        let journal = ArrivalJournal(recording: ArrivalRecording(.recording), clock: ObservedHomeserverClock(continuous: ManualClock()))
        try await store.write { txn throws(StoreFailure) in
            for (id, nid) in [(room, gone), (kept, stays)] {
                try journal.recordPlaced(
                    ArrivalPlacement(
                        room: try txn.intern(id), event: nid, type: "m.room.message", sender: try txn.intern(CompactionStore.alice),
                        stateKey: nil, ownMembership: false, flags: ArrivalFlags([.decryptionPending]), mention: .decided(false), serverTimestamp: nil),
                    in: &txn)
            }
            try journal.recordSettle(of: gone, mention: .decided(false), in: &txn)
        }
        try await store.pruneCandidates()
        try await store.forget(room)
        func entries() async throws -> [EventId?] {
            try await store.read { snapshot throws(StoreFailure) in
                try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: 100, in: snapshot).map(\.event)
            }
        }
        let before = try await entries()

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy()))

        // Assert
        #expect(before == [event, other, event])
        #expect(try await entries() == [other])
        #expect(!(try await store.isInterned(event)))
        await store.release()
    }

    /// A forgotten room whose timeline holds Carol's join accepting the third-party invitation `tok-gone`, next to a kept
    /// room whose timeline holds the join accepting `tok-kept`: the compaction run drops the forgotten room's accepted
    /// tokens with its history (DC 9.9: a token goes only with its room's forget), and the kept room's stay.
    @Test func forgettingARoomDropsItsAcceptedInviteTokens() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        let kept = try RoomId("!kept:example.org")
        try await store.join(forgotten)
        try await store.join(kept)
        try await store.syncBatches([TestEvent.acceptedInvite("$carol-gone", token: "tok-gone", at: 1_700_000_100_000)], prefix: "g", in: forgotten)
        try await store.syncBatches([TestEvent.acceptedInvite("$carol-kept", token: "tok-kept", at: 1_700_000_100_000)], prefix: "k", in: kept)
        let before = try await store.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: forgotten, in: snapshot).acceptedTokens }
        try await store.forget(forgotten)
        let policy = CompactionPolicy(
            budget: .fixed(try StoreBytes(1 << 40)), periodCommits: CompactionPolicy.standard.periodCommits, rowsPerChunk: CompactionPolicy.standard.rowsPerChunk,
            negativeFetchCommits: CompactionPolicy.standard.negativeFetchCommits)

        // Act
        _ = try await store.drain(store.job(policy: policy))
        let after = try await store.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: forgotten, in: snapshot).acceptedTokens }
        let keptAfter = try await store.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: kept, in: snapshot).acceptedTokens }

        // Assert
        #expect(before == ["tok-gone"])
        #expect(after.isEmpty)
        #expect(keptAfter == ["tok-kept"])
        await store.release()
    }

    /// A forgotten room where Alice changed the topic and sent messages, each placed in the main sequence and each a
    /// notification candidate, leaves the projection audit clean once its history is gone: the messages go with their
    /// placements, the topic event stays as state while its placement goes with the timeline, and with the main
    /// sequence deleted no placement is left to need a candidate, so the candidates the journal keeps as recorded are
    /// no longer audited (PN 1.7.11) and the audit asks for no repair; before the compaction the room's candidates
    /// match its placements.
    @Test func forgottenRoomLeavesTheLedgerAuditClean() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        try await store.join(forgotten)
        let events = [TestEvent.topic("$topic", "Gone soon", at: 1_700_000_050_000)]
            + (0..<3).map { TestEvent.message("$x\($0)", body: "x word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(events, prefix: "x", in: forgotten)
        let before = try await store.audit([forgotten])
        try await store.forget(forgotten)
        let policy = CompactionStore.policy(budget: 1 << 40)

        // Act
        _ = try await store.drain(store.job(policy: policy))
        let after = try await store.audit([forgotten])
        let sequences = try await store.count(.sequences, in: forgotten)

        // Assert
        #expect(before.isEmpty)
        #expect(sequences == 0)
        #expect(after.isEmpty, "\(after.map(\.projection))")
        await store.release()
    }

    /// A forgotten room where Alice changed the topic and sent six messages is deleted two rows per chunk, so the run
    /// passes through every partial state: some messages gone while their candidates stay in the journal, every
    /// message gone while the topic's placement and the main sequence remain, and the timeline gone. The projection
    /// audit, run after every chunk, finds nothing to repair in any of them: from the forget's recording until the
    /// room's timeline is gone the audit leaves the room alone (PN 1.7.11), so its verdict never depends on how far
    /// the compaction got.
    @Test func forgottenRoomKeepsTheLedgerAuditCleanAfterEveryChunk() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        try await store.join(forgotten)
        let events = [TestEvent.topic("$topic", "Gone soon", at: 1_700_000_050_000)]
            + (0..<6).map { TestEvent.message("$x\($0)", body: "x word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await store.syncBatches(events, prefix: "x", in: forgotten)
        let before = try await store.audit([forgotten])
        try await store.forget(forgotten)
        let policy = CompactionPolicy(
            budget: .fixed(try StoreBytes(1 << 40)), periodCommits: CompactionPolicy.standard.periodCommits, rowsPerChunk: 2,
            negativeFetchCommits: CompactionPolicy.standard.negativeFetchCommits)
        let job = store.job(policy: policy)

        // Act
        var steps: [ForgottenAuditStep] = []
        var waiting = true
        while waiting, steps.count < 100 {
            try await store.commit(1, chunksOf: job)
            steps.append(
                ForgottenAuditStep(
                    messages: try await store.count(.messages, in: forgotten), items: try await store.count(.items, in: forgotten),
                    sequences: try await store.count(.sequences, in: forgotten),
                    mismatches: try await store.audit([forgotten]).map { "\($0.projection)" }))
            waiting = try await store.read { snapshot throws(StoreFailure) in try ForgottenRoomsProbe.waiting(in: snapshot) }
        }

        // Assert
        #expect(before.isEmpty)
        #expect(!waiting)
        #expect(steps.contains { $0.messages > 0 && $0.messages < 6 })
        #expect(steps.contains { $0.messages == 0 && $0.items > 0 && $0.sequences > 0 })
        #expect(steps.last.map { $0.messages == 0 && $0.items == 0 && $0.sequences == 0 } == true)
        #expect(steps.allSatisfy { $0.mismatches.isEmpty }, "\(steps)")
        await store.release()
    }

    /// Law 11, DC 17 "Job chunk transaction", under chunks of at most 10 rows: two forgotten rooms of 24 messages
    /// each, one with 2 members and one with 120 more member events it keeps as state (12 times a chunk's rows), each
    /// in a store of its own. Every chunk of the forgotten-rooms phase reads at most 10 of the room's rows, so the
    /// costliest chunk of the large room runs no more virtual-machine steps than the costliest chunk of the small one
    /// (counted, not timed; a read of the kept state would add hundreds), while both rooms lose all 24 messages and
    /// keep all their state.
    @Test func forgottenRoomChunkCostDoesNotGrowWithTheStateItKeeps() async throws {
        // Arrange
        let small = try await CompactionStore.make(named: "small")
        let large = try await CompactionStore.make(named: "large")
        let room = try RoomId("!gone:example.org")
        try await small.join(room)
        try await large.join(room, extraMembers: 120)
        try await small.history(24, prefix: "x", in: room)
        try await large.history(24, prefix: "x", in: room)
        let largeStateBefore = try await large.count(.stateEvents, in: room)
        try await small.forget(room)
        try await large.forget(room)
        let policy = CompactionStore.policy(budget: 1 << 40, rowsPerChunk: 10)

        // Act
        let smallChunks = try await small.drainMeasuring(small.job(policy: policy)).filter { $0.forgotten == .roomWaiting }
        let largeChunks = try await large.drainMeasuring(large.job(policy: policy)).filter { $0.forgotten == .roomWaiting }
        let smallCostliest = try #require(smallChunks.map(\.steps).max())
        let largeCostliest = try #require(largeChunks.map(\.steps).max())

        // Assert
        #expect(largeCostliest <= smallCostliest, "large \(largeCostliest) steps, small \(smallCostliest) steps")
        #expect(smallChunks.map(\.processedRows).prefix(3).reduce(0, +) == 24)
        #expect(try await small.count(.messages, in: room) == 0)
        #expect(try await large.count(.messages, in: room) == 0)
        #expect(largeStateBefore == 123)
        #expect(try await large.count(.stateEvents, in: room) == largeStateBefore)
        await small.release()
        await large.release()
    }

    /// DC 16 "Forgotten rooms" and "Run": a chunk's transaction fails after the job's memory moved past it, and the
    /// owner keeps the same job and drains it on (a failed commit is retried, the job instance stays registered). Under
    /// chunks of at most 50 rows, a room of 120 messages loses 47 in a committed chunk; the next chunk's 50 deletions
    /// roll back while the job already stands after them. The pass that deleted something is followed by another from the start, which finds
    /// and deletes those 50 before the timeline goes, so the room ends with no message, no timeline and no waiting
    /// mark, and nothing derived from its messages is left.
    @Test func messagesOfAChunkWhoseCommitFailedAreDeletedBeforeTheTimeline() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!gone:example.org")
        try await store.join(room)
        try await store.history(120, prefix: "x", in: room)
        try await store.forget(room)
        let job = store.job(policy: CompactionStore.policy(budget: 1 << 40))
        try await store.commit(1, chunksOf: job)
        let failed = try await store.failNextChunk(of: job)
        let messagesAfterFailure = try await store.count(.messages, in: room)

        // Act
        try await store.drain(job)

        // Assert
        #expect(failed)
        #expect(messagesAfterFailure == 73)
        #expect(try await store.count(.messages, in: room) == 0)
        #expect(try await store.count(.items, in: room) == 0)
        #expect(try await store.count(.sequences, in: room) == 0)
        #expect(try await store.count(.stateEvents, in: room) == 3)
        #expect(try await store.count(.orphanSearchRows) == 0)
        #expect(try await store.count(.orphanDerivedRows) == 0)
        #expect(!(try await store.read { snapshot throws(StoreFailure) in try ForgottenRoomsProbe.waiting(in: snapshot) }))
        await store.release()
    }

    /// DC 16 "Forgotten rooms" and "Interning": Alice's member event, state the forgotten room keeps, was redacted by a
    /// message-type `m.room.redaction`, and one of the room's messages was redacted too; a later message holds the
    /// store's greatest integer, so neither redaction keeps its `event_ref` row for that reason, and the notification
    /// candidates were pruned, so none keeps it as a candidate's event. The redactions go with
    /// the room's other non-state events; the member event's redaction keeps its `event_ref` row, because the kept
    /// member event names its integer in `redacted_by`, while the message's redaction, whose target went in the same
    /// run, releases its integer.
    @Test func forgottenRoomKeepsTheEventReferenceOfARedactionItsKeptStateNames() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!gone:example.org")
        let member = try EventId("$gone-member1")
        let memberRedaction = try EventId("$gone-member-redaction")
        let messageRedaction = try EventId("$gone-message-redaction")
        try await store.join(room)
        let messages = try await store.history(40, prefix: "x", in: room)
        try await store.redact(messages[5], with: messageRedaction.rawValue, in: room)
        try await store.redact(member, with: memberRedaction.rawValue, in: room)
        try await store.history(1, prefix: "z", in: room)
        try await store.pruneCandidates()
        let redactorBefore = try await store.redactor(of: member)
        let messageRedactorBefore = try await store.redactor(of: messages[5])
        try await store.forget(room)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(budget: 1 << 40)))

        // Assert
        #expect(redactorBefore == memberRedaction.rawValue)
        #expect(messageRedactorBefore == messageRedaction.rawValue)
        #expect(try await store.redactor(of: member) == memberRedaction.rawValue)
        #expect(!(try await store.isStored(memberRedaction)))
        #expect(!(try await store.isInterned(messageRedaction)))
        #expect(!(try await store.isInterned(messages[5])))
        #expect(try await store.count(.messages, in: room) == 0)
        #expect(try await store.count(.stateEvents, in: room) == 3)
        await store.release()
    }

    /// DC 16 "Deleted rows": a room of 30 messages whose notification candidates were pruned is forgotten; when its
    /// history goes, one row it keeps names `$x5` and nothing else does: a receipt, a threaded receipt's root, a desired own marker or its
    /// thread root, the latest reply of a thread rooted at the room's create event, or the fully-read marker (a second
    /// event the row names is the newest message, or the create event for the thread). The messages go, and `$x5` keeps
    /// its `event_ref` row, so the kept row's integer still resolves to its event ID, while `$x6`, which nothing names and
    /// which does not hold the greatest integer, loses its own.
    @Test(arguments: KeptNamingRow.keptByAForgottenRoom)
    func forgottenRoomKeepsTheEventReferenceThatOneKeptRowNames(_ row: KeptNamingRow) async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!gone:example.org")
        try await store.join(room)
        let messages = try await store.history(30, prefix: "x", in: room)
        let second = row == .threadSummaryLatest ? try EventId("$gone-create") : messages[29]
        try await store.pruneCandidates()
        try await store.forget(room)
        try await store.name(messages[5], by: row, alongside: second, in: room)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(budget: 1 << 40)))
        let interned = [try await store.isInterned(messages[5]), try await store.isInterned(messages[6])]

        // Assert
        #expect(try await store.count(.messages, in: room) == 0)
        #expect(interned == [true, false], "\(row)")
        await store.release()
    }

    /// DC 16 "Interning": a forgotten room's thread unread scope rooted at `$x5` is the only row naming it when the
    /// room's history goes (its candidates were pruned). The unread recount of the emptied timeline drops the scope, so
    /// the integer the purge kept for it is interning residue that nothing names any more: the same run releases it,
    /// as it releases `$x6`, which nothing named at all.
    @Test func forgottenRoomReleasesTheIntegerOfAThreadUnreadScopeTheRecountDropped() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!gone:example.org")
        try await store.join(room)
        let messages = try await store.history(30, prefix: "x", in: room)
        try await store.pruneCandidates()
        try await store.forget(room)
        try await store.name(messages[5], by: .unreadRoot, alongside: messages[29], in: room)
        let scopesBefore = try await store.unread(of: room).filter { $0.scope == 3 }.count

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(budget: 1 << 40)))
        let interned = [try await store.isInterned(messages[5]), try await store.isInterned(messages[6])]
        let scopesAfter = try await store.unread(of: room).filter { $0.scope == 3 }.count

        // Assert
        #expect(scopesBefore == 1)
        #expect(scopesAfter == 0)
        #expect(try await store.count(.messages, in: room) == 0)
        #expect(interned == [false, false])
        #expect(try await store.count(.residueMarks) == 0)
        await store.release()
    }

    /// DC 16 "Deleted rows": a forgotten room's thread rooted at `$x5` whose latest reply is `$x6` names neither once
    /// both are deleted, because the thread's summary goes with its root in the same purge; with the candidates pruned
    /// and neither holding the greatest integer, both lose their `event_ref` row.
    @Test func forgottenRoomReleasesAThreadWhoseOnlyNameIsItsOwnSummary() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!gone:example.org")
        try await store.join(room)
        let messages = try await store.history(30, prefix: "x", in: room)
        try await store.name(messages[6], by: .threadSummaryLatest, alongside: messages[5], in: room)
        try await store.pruneCandidates()
        try await store.forget(room)

        // Act
        try await store.drain(store.job(policy: CompactionStore.policy(budget: 1 << 40)))
        let interned = [try await store.isInterned(messages[5]), try await store.isInterned(messages[6])]

        // Assert
        #expect(try await store.count(.messages, in: room) == 0)
        #expect(interned == [false, false])
        await store.release()
    }

    /// Law 11, DC 17 "Job chunk transaction", under chunks of at most 10 rows: two forgotten rooms of 24 messages
    /// each, each in a store of its own; in the small one Alice and one more member hold a receipt at the 12th message,
    /// in the large one Alice and 120 more members (12 times a chunk's rows); the notification candidates were pruned,
    /// so only the receipts keep a deleted message's integer. Whether a kept receipt names a deleted event is a seek of
    /// that event, never a read of every receipt of the room, so the costliest chunk of the large room runs no more
    /// virtual-machine steps than the costliest chunk of the small one (counted, not timed), and in both the receipt
    /// keeps the named event's `event_ref` row while every message goes.
    @Test func forgottenRoomChunkCostDoesNotGrowWithTheReceiptsOfItsMembers() async throws {
        // Arrange
        let small = try await CompactionStore.make(named: "small")
        let large = try await CompactionStore.make(named: "large")
        let room = try RoomId("!gone:example.org")
        try await small.join(room)
        try await large.join(room)
        let smallMessages = try await small.history(24, prefix: "x", in: room)
        let largeMessages = try await large.history(24, prefix: "x", in: room)
        try await small.receipt(of: CompactionStore.alice, at: smallMessages[11], in: room)
        try await large.receipt(of: CompactionStore.alice, at: largeMessages[11], in: room)
        try await small.receipts(ofMembers: 1, at: smallMessages[11], in: room)
        try await large.receipts(ofMembers: 120, at: largeMessages[11], in: room)
        try await small.pruneCandidates()
        try await large.pruneCandidates()
        try await small.forget(room)
        try await large.forget(room)
        let policy = CompactionStore.policy(budget: 1 << 40, rowsPerChunk: 10)

        // Act
        let smallChunks = try await small.drainMeasuring(small.job(policy: policy)).filter { $0.forgotten == .roomWaiting }
        let largeChunks = try await large.drainMeasuring(large.job(policy: policy)).filter { $0.forgotten == .roomWaiting }
        let smallCostliest = try #require(smallChunks.map(\.steps).max())
        let largeCostliest = try #require(largeChunks.map(\.steps).max())

        // Assert
        #expect(largeCostliest <= smallCostliest, "large \(largeCostliest) steps, small \(smallCostliest) steps")
        #expect(try await small.count(.messages, in: room) == 0)
        #expect(try await large.count(.messages, in: room) == 0)
        #expect(try await small.isInterned(smallMessages[11]))
        #expect(try await large.isInterned(largeMessages[11]))
        #expect(!(try await large.isInterned(largeMessages[10])))
        await small.release()
        await large.release()
    }
}

/// Whether a forgotten room still waits, as the trigger reads it.
enum ForgottenRoomsProbe {
    /// The compaction job's marks.
    static func waiting(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        !(try JobMarks.next(job: CompactionJob.name, limit: 1, in: snapshot)).isEmpty
    }
}

/// The forgotten room after one chunk of its deletion, and what the projection audit reported then.
struct ForgottenAuditStep: Sendable, CustomStringConvertible {
    /// Its non-state events left.
    let messages: Int64
    /// Its timeline items left.
    let items: Int64
    /// Its sequences left.
    let sequences: Int64
    /// The projections the audit found different from their rebuild.
    let mismatches: [String]

    /// The counts and the mismatches, for a failure message.
    var description: String { "messages \(messages), items \(items), sequences \(sequences), mismatches \(mismatches)" }
}
