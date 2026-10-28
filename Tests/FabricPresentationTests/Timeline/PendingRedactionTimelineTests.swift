import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The per-item pending redaction and the per-item facts read beside it (CR-W14-20; DC 9.9; ES 1.8.5): an open timeline
/// over a real account store reads a redaction queued or sending against one of its events in the snapshot of the row,
/// changes only that row when it does, and drops it in the commit that redacts the event; a thread root's badge leaves
/// out an ignored user's reply once the ignore list changes, with no new event.
@MainActor
@Suite(.scratchDirectory)
struct PendingRedactionTimelineTests {
    /// The room.
    nonisolated static let room = try! RoomId("!pending:example.org")

    /// An unsend queued against the account's own message shows on that row only (one update, no other row re-laid
    /// out) as queued and an unsend; a removal of alice's message, sending with its reason, as a removal; the unsend's
    /// refusal ends its pending look.
    @Test func pendingRedactionIsReadWithItsRowAndChangesOnlyThatRow() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Pending", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$own", in: Self.room, from: PresentationStore.me, body: "mine", at: 1_700_000_100_000),
            TestMessage("$theirs", in: Self.room, body: "theirs", at: 1_700_000_200_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let unsend = try TransactionId("unsend")
        let removal = try TransactionId("removal")

        // Act
        try await Self.queue(unsend, of: "$own", phase: .queued, content: "{}", in: store)
        await frames.run { model.statistics.applications == 2 }
        let queued = Self.pending(in: model)
        let queuedDiff = Self.diff(of: model)
        try await Self.queue(removal, of: "$theirs", phase: .sending, content: #"{"reason":"spam"}"#, in: store)
        await frames.run { model.statistics.applications == 3 }
        let sending = Self.pending(in: model)
        try await Self.refuse(unsend, in: store)
        await frames.run { model.statistics.applications == 4 }
        let refused = Self.pending(in: model)

        // Assert
        let unsendMark = PendingRedactionMark.pending(PendingRedaction(transaction: unsend, progress: .queued, purpose: .unsend, reason: .none))
        let removalMark = PendingRedactionMark.pending(PendingRedaction(transaction: removal, progress: .sending, purpose: .removal, reason: .stated("spam")))
        #expect(queued == ["$own": unsendMark, "$theirs": .none])
        #expect(queuedDiff.map(\.removals) == [])
        #expect(queuedDiff.map(\.insertions) == [])
        #expect(queuedDiff.map(\.moves.isEmpty) == true)
        #expect(queuedDiff.map(\.updates.count) == 1)
        #expect(sending == ["$own": unsendMark, "$theirs": removalMark])
        #expect(refused == ["$own": .none, "$theirs": removalMark])
        await store.release()
    }

    /// A removal the server took (`sent`) still shows as sending until sync places its redaction; the commit that stores
    /// the redaction, redacts the message and reconciles the redaction's row shows the row redacted with no pending
    /// redaction left.
    @Test func pendingRedactionClearsInTheCommitThatRedactsItsEvent() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Pending", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$theirs", in: Self.room, body: "theirs", at: 1_700_000_200_000)])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let removal = try TransactionId("removal")
        try await Self.queue(removal, of: "$theirs", phase: .sent("$redaction"), content: "{}", in: store)
        await frames.run { model.statistics.applications == 2 }
        let answered = Self.rows(of: model)

        // Act
        try await Self.syncReconciling(
            #"{"event_id":"$redaction","type":"m.room.redaction","sender":"@me:example.org","origin_server_ts":1700000300000,"redacts":"$theirs","content":{"redacts":"$theirs"}}"#,
            in: store)
        await frames.run { model.statistics.applications == 3 }
        let landed = Self.rows(of: model)

        // Assert
        #expect(
            answered == [
                ShownRow(
                    event: "$theirs", redacted: false,
                    pending: .pending(PendingRedaction(transaction: removal, progress: .sending, purpose: .removal, reason: .none)))
            ])
        #expect(landed == [ShownRow(event: "$theirs", redacted: true, pending: .none)])
        await store.release()
    }

    /// DC 9.9 in the thread badge: once bob is ignored (an `ignored_user` row and `accountData` marked at the room, as
    /// the sync write of `m.ignored_user_list` does), the root's badge counts only alice's reply, without any new event.
    @Test func threadBadgeDropsAnIgnoredReplyWhenTheIgnoreListChanges() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "root", at: 1_700_000_100_000), Self.reply("$reply-alice", from: PresentationStore.alice, at: 1_700_000_200_000),
            Self.reply("$reply-bob", from: PresentationStore.bob, at: 1_700_000_300_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let before = Self.badge(of: "$root", in: model)

        // Act
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                PendingTestIgnore.insert, try txn.intern(PresentationStore.bob), effect: .changes([.accountData: [.account, .room(Self.room)]]))
        }
        await frames.run { model.statistics.applications == 2 }
        let after = Self.badge(of: "$root", in: model)

        // Assert
        #expect(before == .root(replies: .exact(2), participation: .no))
        #expect(after == .root(replies: .exact(1), participation: .no))
        await store.release()
    }

    /// A thread reply of `sender` to `$root`.
    nonisolated static func reply(_ id: String, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"$root"}}"#, at: timestamp)
    }

    /// The redaction row `transaction` of `target` at `phase`, as `sync.redact`'s import and steps write it.
    nonisolated static func queue(_ transaction: TransactionId, of target: String, phase: TestRedactionPhase, content: String, in store: PresentationStore) async throws {
        let event = try EventId(target)
        try await store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            let targetNid = try txn.intern(event, receivedIn: room).nid
            let sealed = try txn.seal(Array(content.utf8), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(transaction))
            let sent: EventNid? =
                switch phase {
                case .sent(let id): try txn.intern(try Self.event(id), receivedIn: room).nid
                case .queued, .sending: nil
                }
            try txn.execute(
                PendingTestOutgoing.insert, PendingTestRow(transaction: transaction, room: room, target: targetNid, content: sealed, phase: phase.code, sent: sent),
                effect: .changes([.outgoing: [.room(Self.room), .event(Self.room, event)]]))
        }
    }

    /// Writes the refusal of the redaction row `transaction`, as `RedactKind.failing` does.
    nonisolated static func refuse(_ transaction: TransactionId, in store: PresentationStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                PendingTestRefusal.update, transaction.rawValue, effect: .changes([.outgoing: [.room(Self.room), .event(Self.room, try Self.event("$own"))]]))
        }
    }

    /// Stores the event `json` at the room's live end in one commit with its redaction applied and its outgoing row
    /// reconciled, as the batch pipeline's settlement does (DC 8.7, 12.6).
    nonisolated static func syncReconciling(_ json: String, in store: PresentationStore) async throws {
        guard case .valid(let event, let raw) = try PresentationStore.event(json, in: room) else {
            throw PendingTestError.undecodable
        }
        let batchEvent = BatchEvent(event, raw: raw.bytes)
        let edges = SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20), since: nil, epoch: 1)
        let batch = try ServerOrderedBatch(room: room, events: [batchEvent], arrival: .liveSync, edges: .sync(edges))
        try await store.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: [event.eventId], room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
                try OutgoingReconciliation.settle([event], room: room, account: PresentationStore.me, in: &txn)
            }
        }
    }

    /// An event ID known to be valid.
    nonisolated static func event(_ id: String) throws(StoreFailure) -> EventId {
        guard let event = try? EventId(id) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test event ID"))
        }
        return event
    }

    /// The pending redaction of each event row the model shows, by event ID.
    static func pending(in model: TimelineModel) -> [String: PendingRedactionMark] {
        Dictionary(uniqueKeysWithValues: rows(of: model).map { ($0.event, $0.pending) })
    }

    /// The event rows the model shows: message or redacted, with their pending redaction.
    static func rows(of model: TimelineModel) -> [ShownRow] {
        model.rows.compactMap { row -> ShownRow? in
            switch row.content {
            case .message(let message): ShownRow(event: message.header.event.rawValue, redacted: false, pending: message.header.pendingRedaction)
            case .redacted(let header): ShownRow(event: header.event.rawValue, redacted: true, pending: header.pendingRedaction)
            default: nil
            }
        }
    }

    /// The thread badge of `root`'s row.
    static func badge(of root: String, in model: TimelineModel) -> ThreadMark? {
        model.rows.compactMap { row -> ThreadMark? in
            guard case .message(let message) = row.content, message.header.event.rawValue == root else {
                return nil
            }
            return message.header.thread
        }.first
    }

    /// The diff of the model's last application.
    static func diff(of model: TimelineModel) -> ListDiff? {
        guard case .loaded(let loaded) = model.content else {
            return nil
        }
        return loaded.output.diff
    }
}

/// One event row as these tests compare it.
struct ShownRow: Equatable {
    /// The event ID.
    let event: String
    /// Whether it shows redacted.
    let redacted: Bool
    /// Its pending redaction.
    let pending: PendingRedactionMark
}

/// The phase a test redaction row is written at.
enum TestRedactionPhase: Sendable {
    /// Queued (code 1).
    case queued
    /// Sending (code 4).
    case sending
    /// Sent as this redaction event (code 5).
    case sent(String)

    /// `outgoing.phase`.
    var code: Int64 {
        switch self {
        case .queued: 1
        case .sending: 4
        case .sent: 5
        }
    }
}

/// Why a test helper stopped.
enum PendingTestError: Error {
    /// A test event did not decode.
    case undecodable
}

/// The bindings of a test redaction row.
struct PendingTestRow: SQLBindable {
    /// `txn_id`.
    let transaction: TransactionId
    /// `room_nid`.
    let room: RoomNid
    /// `target_event_nid`.
    let target: EventNid
    /// `content`.
    let content: SealedBlob
    /// `phase`.
    let phase: Int64
    /// `event_nid` of a sent row.
    let sent: EventNid?

    /// Binds the six parameters in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try Parameters(transaction.rawValue, room, target, content, phase, sent).bind(to: &cursor)
    }
}

/// Writes a redaction's `outgoing` row (kind 5, target kind 2).
enum PendingTestOutgoing: StoreStatement {
    /// The row.
    case insert

    /// The row's columns.
    typealias Bindings = PendingTestRow

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn,
                              thread_root_nid, content, phase, progress, failure, event_nid, created_commit)
        VALUES (?1, randomblob(16), ?2, (SELECT count(*) FROM outgoing), 5, 2, ?3, NULL, NULL, ?4, ?5, NULL, NULL, ?6,
                (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a redaction row's refusal (`failed`, `rejected(M_FORBIDDEN)`).
enum PendingTestRefusal: StoreStatement {
    /// The update.
    case update

    /// The row's transaction ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        #"UPDATE outgoing SET phase = 7, failure = '{"failure":"rejected","code":"M_FORBIDDEN"}', event_nid = NULL WHERE txn_id = ?1"#
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Adds one `ignored_user` row.
enum PendingTestIgnore: StoreStatement {
    /// Adds the user.
    case insert

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
