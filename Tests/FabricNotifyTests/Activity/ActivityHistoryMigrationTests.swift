import FabricCore
import FabricNotify
import FabricRichText
import FabricStore
import FabricTestScratchTesting
import Testing

/// Archives the retained legacy record batches while the new inbox continues serving live events.
@Suite(.scratchDirectory)
struct ActivityHistoryMigrationTests {
    @Test func interruptedHighlightImportResumesWithoutInflatingUnread() async throws {
        let legacy = try await LedgerFixture.make(initialSchema: NotifyMigrationTests.versionTwoModules())
        let room = try RoomId("!archive:example.org")
        let sender = try UserId("@sender:example.org")
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        let inbox = ActivityInbox(account: LedgerFixture.account, user: LedgerFixture.me, plaintext: legacy.plaintext, vocabulary: words)
        var mentionQuery = ActivityQuery()
        mentionQuery.types = .mentions
        let query = mentionQuery
        try await legacy.createRoom(room, members: [sender])
        let prior = (0..<501).map { TestEvent.text("$history-\($0)", from: sender, "Archived \($0)") }
        try await legacy.sync(room, prior, origin: LedgerOrigins.live())
        try await legacy.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(legacyHighlights, NoBindings(), effect: .bookkeeping)
        }
        let now = legacy.instants.now
        let steps = try await legacy.writer.runPendingMigrations(
            LedgerFixture.modules(), trace: .random(), context: CommitContext(attention: .none, now: now, receivedAt: now))
        #expect(steps.count == 6)

        let owner = try await legacy.reopened(projectsActivity: true)
        let pending = try await owner.read { txn throws(StoreFailure) in try txn.runningMigrationJobs() }
        #expect(pending.map(\.job) == [ActivityHistoryMigration.id])
        #expect(pending.first?.fraction.total == 501)
        let migration = ActivityHistoryMigration()

        #expect(try await advance(migration, using: owner) == .progressed(processed: 250))
        let live = TestEvent.text("$during-migration", from: sender, "Current mention", mentions: [LedgerFixture.me])
        try await owner.sync(room, [live], origin: LedgerOrigins.live(since: "after-backfill-started"))
        #expect(try await advance(migration, using: owner) == .progressed(processed: 250))
        let partial = try await owner.read { snapshot throws(StoreFailure) in try inbox.read(query, in: snapshot) }
        #expect(partial.matchingGroups == 501)
        #expect(partial.badge == .count(1))

        let reopened = try await owner.reopened()
        #expect(try await advance(migration, using: reopened) == .finished(processed: 1))
        #expect(try await advance(migration, using: reopened) == .complete)
        let complete = try await reopened.read { snapshot throws(StoreFailure) in try inbox.read(query, in: snapshot) }
        #expect(complete.matchingGroups == 502)
        #expect(complete.badge == .count(1))
        let unread = try await reopened.read { snapshot throws(StoreFailure) in
            var onlyUnread = query
            onlyUnread.unreadOnly = true
            return try inbox.read(onlyUnread, in: snapshot)
        }
        #expect(unread.groups.flatMap(\.members) == [live.id.rawValue])
        await reopened.release()
    }

    /// The real owner resumes from the migration job’s committed cursor.
    private func advance(_ migration: ActivityHistoryMigration, using owner: LedgerFixture) async throws -> DataMigrationChunkOutcome {
        try await owner.write(.commandImport(.random())) { txn throws(StoreFailure) in
            guard case .running(let progress) = try txn.migrationJob(ActivityHistoryMigration.id) else { return .complete }
            return try txn.runMigrationChunk(migration, expecting: progress.cursor)
        }
    }
}

/// Represents the highlight rows an earlier Fabric build persisted before Activity existed.
private let legacyHighlights: some StoreStatement<NoBindings> = NotifyModule.statement(
    """
    INSERT INTO notify_history (room_nid, event_id, thread_kind, thread_root_id, kind, origin_ts)
    SELECT e.room_nid, r.event_id, 1, NULL, 1, e.origin_ts
    FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
    WHERE r.event_id LIKE '$history-%' ORDER BY e.event_nid
    ON CONFLICT (event_id) DO UPDATE SET kind = excluded.kind
    """
)
