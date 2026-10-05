import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Thread assignment, thread summaries and the per-thread order (DC 8.5, C89).
@Suite(.scratchDirectory)
struct ThreadTests {
    /// A reaction, an edit and a reaction to that edit of a thread reply all belong to the reply's thread,
    /// while the root stays in the main timeline (relations mode 6).
    @Test func reactionAndEditToThreadReplyStayOutOfMain() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("threads")
        let events: [TestEvent] = [
            .message("root", "topic"),
            .threadReply("reply", root: "root", "answer"),
            .reaction("reply-thumb", to: "reply", key: "👍", sender: RelationsFixture.carol),
            .edit("reply-edit", of: "reply", "better answer", timestamp: 2_000),
            .reaction("edit-thumb", to: "reply-edit", key: "👍", sender: RelationsFixture.carol),
        ]

        // Act
        try await fixture.store(events, in: room)
        let assignments = try await fixture.read { snapshot throws(StoreFailure) in
            try ["root", "reply", "reply-thumb", "reply-edit", "edit-thumb"].map { name throws(StoreFailure) in
                try RelationsRead.threadAssignment(of: EventID.make(name), in: snapshot)
            }
        }

        // Assert
        let thread = ThreadAssignmentRead.thread(root: EventID.make("root"))
        #expect(assignments == [.main, thread, thread, thread, thread])
    }

    /// A relation to an event that is not stored waits for it, and is resolved into the target's thread in
    /// the transaction that stores the target; the redaction of a reply inherits the thread the redacted
    /// reply keeps through its slot, and so does the reaction to it.
    @Test func relationToUnknownTargetResolvesWhenTargetArrives() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("late")
        try await fixture.store(
            [.message("root", "topic"), .reaction("early-thumb", to: "late-reply", key: "👍", sender: RelationsFixture.carol)], in: room)
        let waiting = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadAssignment(of: EventID.make("early-thumb"), in: snapshot)
        }

        // Act
        try await fixture.store([.threadReply("late-reply", root: "root", "here now")], in: room)
        try await fixture.appendLive(
            [ThreadLiveReply(event: EventID.make("late-reply"), root: EventID.make("root"))], room: room, nextBatch: "s1",
            liveGapSequence: 0)
        try await fixture.store([.redaction("redact-reply", of: "late-reply")], in: room)
        let resolved = try await fixture.read { snapshot throws(StoreFailure) in
            try ["early-thumb", "redact-reply"].map { name throws(StoreFailure) in
                try RelationsRead.threadAssignment(of: EventID.make(name), in: snapshot)
            }
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(waiting == .unresolved(waitsOn: EventID.make("late-reply")))
        #expect(resolved == [.thread(root: EventID.make("root")), .thread(root: EventID.make("root"))])
        #expect(audit.mismatches == [])
    }

    /// The latest reply is the one first stored last while no reply is placed in the main sequence, and the
    /// greatest main-sequence key once replies are placed; the summary exists without the root, and the
    /// user's root makes the user a participant once it arrives.
    @Test func threadSummaryTakesLatestByMainOrderElseByCommit() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("summary")
        try await fixture.store([.threadReply("reply-a", root: "root", "a", timestamp: 9_000)], in: room)
        try await fixture.store([.threadReply("reply-b", root: "root", "b", timestamp: 1_000)], in: room)
        let unplaced = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("root"), in: snapshot)
        }

        // Act
        try await fixture.place([EventID.make("reply-b"), EventID.make("reply-a")], in: room, from: 10)
        try await fixture.store([.message("root", "topic", sender: RelationsFixture.alice)], in: room)
        let placed = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("root"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(unplaced.latest == EventID.make("reply-b"))
        #expect(unplaced.participation == .no)
        #expect(unplaced.replies == .exact(2))
        #expect(placed.latest == EventID.make("reply-a"))
        #expect(placed.participation == .yes)
        #expect(audit.mismatches == [])
    }

    /// A valid thread-reply row stored under another room, naming a root, is stale (a valid reply lies in its
    /// root's home) and counts for nothing: when a new reply commits, `apply` summarises only the replies of the
    /// root's room, as the whole-room rebuild does, so the thread has two replies, not three, and the audit finds
    /// nothing.
    @Test func applyIgnoresAStaleThreadReplyRowOfAnotherRoom() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("applyStaleReply")
        let elsewhere = RoomID.make("applyStaleReplyElsewhere")
        try await fixture.store([.message("apply-stale-root", "topic"), .threadReply("apply-stale-first", root: "apply-stale-root", "a")], in: room)
        try await fixture.store(
            [.threadReply("apply-stale-reply", root: "apply-stale-root", "b", sender: RelationsFixture.carol)], in: elsewhere)
        try await SchemaFixture.write(fixture.writer) { txn throws(StoreFailure) in
            try ChunkedRebuilds.revalidate(EventID.make("apply-stale-reply"), txn: &txn)
        }

        // Act
        try await fixture.store([.threadReply("apply-stale-second", root: "apply-stale-root", "c")], in: room)
        let summary = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("apply-stale-root"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(summary.replies == .exact(2))
        #expect(summary.latest == EventID.make("apply-stale-second"))
        #expect(summary.participation == .no)
        #expect(audit.mismatches == [])
    }

    /// A redacted reply loses its relation with its content but keeps the thread it holds a slot in, so it
    /// never falls into the main timeline; it no longer counts as a reply.
    @Test func redactedReplyKeepsItsThreadSlot() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("slot")
        try await fixture.store([.message("root", "topic"), .threadReply("reply", root: "root", "oops")], in: room)
        try await fixture.appendLive(
            [ThreadLiveReply(event: EventID.make("reply"), root: EventID.make("root"))], room: room, nextBatch: "s1", liveGapSequence: 0)

        // Act
        try await fixture.store([.redaction("redact-reply", of: "reply")], in: room)
        let assignment = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadAssignment(of: EventID.make("reply"), in: snapshot)
        }
        let summary = try await fixture.read { snapshot throws(StoreFailure) in
            try RelationsRead.threadSummary(of: EventID.make("root"), in: snapshot)
        }
        let audit = try await fixture.audit([room])

        // Assert
        #expect(assignment == .thread(root: EventID.make("root")))
        #expect(summary == .noReplies)
        #expect(audit.mismatches == [])
    }

    /// A new thread starts with a gap back to nothing known; a later batch at the same live-gap counter
    /// appends contiguously; after a gap at the room's live end the next reply follows a new thread gap from
    /// the batch's `next_batch` to the thread's `continuous_through`; a reply that holds a slot keeps it.
    @Test func liveAppendsAreContiguousOnlyWithoutARoomGap() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("order")
        try await fixture.store(
            [
                .message("root", "topic"), .threadReply("r1", root: "root", "1"), .threadReply("r2", root: "root", "2"),
                .threadReply("r3", root: "root", "3"), .threadReply("r4", root: "root", "4"),
            ], in: room)
        func replies(_ names: [String]) -> [ThreadLiveReply] {
            names.map { ThreadLiveReply(event: EventID.make($0), root: EventID.make("root")) }
        }

        // Act
        try await fixture.appendLive(replies(["r1", "r2"]), room: room, nextBatch: "s1", liveGapSequence: 0)
        try await fixture.appendLive(replies(["r3", "r1"]), room: room, nextBatch: "s2", liveGapSequence: 0)
        try await fixture.appendLive(replies(["r4"]), room: room, nextBatch: "s3", liveGapSequence: 1)
        let rows = try await fixture.read { snapshot throws(StoreFailure) in
            (try snapshot.query(TestThreadItems.ofRoot, EventID.make("root").rawValue),
             try snapshot.query(TestThreadGaps.ofRoot, EventID.make("root").rawValue))
        }

        // Assert
        let reserve = Int64(1) << 32
        #expect(
            rows.0 == [
                TestThreadItem(major: 1, slot: "gap"), TestThreadItem(major: reserve, slot: "$r1"),
                TestThreadItem(major: reserve + 1, slot: "$r2"), TestThreadItem(major: reserve + 2, slot: "$r3"),
                TestThreadItem(major: reserve + 3, slot: "gap"), TestThreadItem(major: 2 * reserve + 2, slot: "$r4"),
            ])
        #expect(rows.1 == [TestThreadGap(from: "s1", to: nil), TestThreadGap(from: "s3", to: "s2")])
    }
}

extension ThreadSummaryRead {
    /// The latest reply, `nil` without replies.
    var latest: EventId? {
        switch self {
        case .summary(let summary): summary.latest
        case .noReplies: nil
        }
    }

    /// The participation, `nil` without replies.
    var participation: Participation? {
        switch self {
        case .summary(let summary): summary.participation
        case .noReplies: nil
        }
    }
}

/// One thread item: its key's major and what it holds.
struct TestThreadItem: Sendable, Equatable, SQLRowDecodable {
    /// The key's major.
    let major: Int64
    /// The event ID, or `gap`.
    let slot: String

    /// An expected item.
    init(major: Int64, slot: String) {
        self.major = major
        self.slot = slot
    }

    /// Decodes `order_key, event_id` (`NULL` for a gap).
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let key = try row.blob(0)
        major = Int64(bitPattern: key.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } ^ (1 << 63))
        slot = try row.optionalText(1) ?? "gap"
    }
}

/// One thread gap's tokens.
struct TestThreadGap: Sendable, Equatable, SQLRowDecodable {
    /// `from_token`.
    let from: String
    /// `to_token`.
    let to: String?

    /// An expected gap.
    init(from: String, to: String?) {
        self.from = from
        self.to = to
    }

    /// Decodes `from_token, to_token`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        from = try row.text(0)
        to = try row.optionalText(1)
    }
}

/// A thread's items in order.
private enum TestThreadItems: StoreQuery {
    /// The items.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// One item.
    typealias Row = TestThreadItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.order_key, f.event_id FROM thread_item AS i
        JOIN event_ref AS r ON r.event_nid = i.root_nid
        LEFT JOIN event_ref AS f ON f.event_nid = i.event_nid
        WHERE r.event_id = ? ORDER BY i.order_key
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's gaps in creation order.
private enum TestThreadGaps: StoreQuery {
    /// The gaps.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// One gap.
    typealias Row = TestThreadGap

    /// The SQL.
    var sql: StaticString {
        """
        SELECT g.from_token, g.to_token FROM thread_gap AS g JOIN event_ref AS r ON r.event_nid = g.root_nid
        WHERE r.event_id = ? ORDER BY g.gap_id
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
