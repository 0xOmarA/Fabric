import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The account's own reactions as a timeline row carries them (DC 8.4; `event_annotations.md`): what taking each back
/// acts on travels with the pill, the annotation event of a confirmed reaction and the transaction of one on its way.
@MainActor
@Suite(.scratchDirectory)
struct OwnReactionMarkTests {
    /// The room.
    nonisolated static let room = try! RoomId("!reactions:example.org")

    /// A synced own 👍 reads `reacted` with its annotation event, a 🎉 still in the queue reads `sending` with its
    /// transaction, and a reaction of alice's alone reads `none`.
    @Test func ownReactionMarksCarryTheAnnotationOrTheOutgoingItem() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Reactions", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$message", in: Self.room, body: "react to me", at: 1_700_000_100_000),
            .reaction("$thumb-me", to: "$message", key: "👍", in: Self.room, from: PresentationStore.me, at: 1_700_000_200_000),
            .reaction("$heart-alice", to: "$message", key: "❤", in: Self.room, from: PresentationStore.alice, at: 1_700_000_300_000),
        ])
        let party = try TransactionId("party")
        try await Self.queueReaction(party, key: "🎉", to: "$message", in: store)
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        // Act
        await frames.run { model.statistics.applications == 1 }
        let reactions = model.rows.compactMap { row -> [ReactionItem]? in
            guard case .message(let message) = row.content else {
                return nil
            }
            return message.header.reactions
        }.first

        // Assert
        #expect(reactions?.map(\.key) == ["❤", "👍", "🎉"])
        #expect(reactions?.map(\.count) == [1, 1, 1])
        #expect(reactions?.map(\.own) == [.none, .reacted(try EventId("$thumb-me")), .sending(party)])
        await store.release()
    }

    /// The outgoing row of the account's reaction `transaction` with `key` to `target`, queued, as `sync.sendRoomEvent`'s
    /// import writes it.
    nonisolated static func queueReaction(_ transaction: TransactionId, key: String, to target: String, in store: PresentationStore) async throws {
        let event = try EventId(target)
        let content = #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target)","key":"\#(key)"}}"#
        try await store.write { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            let targetNid = try txn.intern(event, receivedIn: room).nid
            let sealed = try txn.seal(Array(content.utf8), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(transaction))
            try txn.execute(
                ReactionTestOutgoing.insert, ReactionTestRow(transaction: transaction, room: room, target: targetNid, content: sealed),
                effect: .changes([.outgoing: [.room(Self.room), .event(Self.room, event)]]))
        }
    }
}

/// The bindings of a test reaction row.
struct ReactionTestRow: SQLBindable {
    /// `txn_id`.
    let transaction: TransactionId
    /// `room_nid`.
    let room: RoomNid
    /// `target_event_nid`.
    let target: EventNid
    /// `content`.
    let content: SealedBlob

    /// Binds the four parameters in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try Parameters(transaction.rawValue, room, target, content).bind(to: &cursor)
    }
}

/// Writes a queued reaction's `outgoing` row (kind 3, target kind 2).
enum ReactionTestOutgoing: StoreStatement {
    /// The row.
    case insert

    /// The row's columns.
    typealias Bindings = ReactionTestRow

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn,
                              thread_root_nid, content, phase, progress, failure, event_nid, created_commit)
        VALUES (?1, randomblob(16), ?2, (SELECT count(*) FROM outgoing), 3, 2, ?3, NULL, NULL, ?4, 1, NULL, NULL, NULL,
                (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
