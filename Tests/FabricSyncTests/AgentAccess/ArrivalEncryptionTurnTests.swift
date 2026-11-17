import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// Which `m.room.encryption` an arrival's parts read as turning encryption on (agent access 4.10 "Mid-session",
/// `ArrivalEventParts.turnsEncryptionOn`): the one the store's sticky encryption state took the room's settings from
/// (DC 9.4), read from the store and never from `unsigned.prev_content`. The rooms are written as the sync engine's
/// room ingest writes them: the state ingest of the delta, then the merge of its timeline, in one transaction.
@Suite(.scratchDirectory)
struct ArrivalEncryptionTurnTests {
    /// The `m.room.encryption` alice sends first.
    static let first = UnreadEvent(
        id: try! EventId("$encryption-first"), sender: UnreadFixture.alice, type: "m.room.encryption", stateKey: "",
        content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)

    /// alice turns encryption on in an unencrypted room, which the account reads in a sync's timeline; she then sends
    /// `m.room.encryption` again with a rotation period, and the account's next sync is limited, so the re-sent event
    /// reaches it first in that sync's legacy `state` section without `unsigned.prev_content`, as tuwunel sends it there,
    /// and a gap fill then places it in the timeline after the horizon with its `prev_content`. The store keeps the
    /// first copy it received, so the re-sent event's stored parts have no `prev_content`; still only the first event
    /// reads as turning encryption on (the breach: "no `prev_content`" read as "the first", so the re-sent event ended
    /// a hidden room's subscriptions with an update a legacy session passes on).
    @Test func aResentEncryptionStoredWithoutItsPreviousContentTurnsNothingOn() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let room = SendHarness.room
        let settings = #"{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_ms":3600000}"#
        let stripped = UnreadEvent(
            id: try EventId("$encryption-again"), sender: UnreadFixture.alice, type: "m.room.encryption", stateKey: "", content: settings)
        let placed = UnreadEvent(
            id: stripped.id, sender: UnreadFixture.alice, type: "m.room.encryption", stateKey: "", content: settings,
            unsigned: #"{"prev_content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#)
        try await Self.ingest(room, state: [], timeline: [Self.first, UnreadEvent.message("$before")], edges: try UnreadEdges.first(), in: harness)
        try await Self.ingest(
            room, state: [stripped], timeline: [UnreadEvent.message("$after")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 1),
            in: harness)
        try await Self.fillOldestGap(room, with: [placed], in: harness)
        let account = harness.schema.store.account

        // Act
        let parts = try await harness.read { snapshot throws(StoreFailure) in
            try [Self.first.id, stripped.id].map { id throws(StoreFailure) in try ArrivalEventReading.event(id, account: account, in: snapshot) }
        }

        // Assert
        #expect(parts.map { $0?.type } == ["m.room.encryption", "m.room.encryption"])
        #expect(parts.last??.previousContent == nil)
        #expect(parts.map { $0?.turnsEncryptionOn } == [true, false])
    }

    /// Applies one sync delta of `room` as the room ingest does: the state ingest of a legacy `state` section holding
    /// `state` and a timeline of `timeline`, then the merge of the timeline with `edges`, in one transaction.
    static func ingest(_ room: RoomId, state: [UnreadEvent], timeline: [UnreadEvent], edges: SyncTimelineEdges, in harness: SendHarness) async throws {
        let decoded = { (events: [UnreadEvent]) throws -> [Decoded<TimelineEvent>] in
            try events.map { try RoomEvents.decode(String(decoding: $0.batchEvent.raw, as: UTF8.self), in: room) }
        }
        let delta = RoomDelta(
            room: room, section: .join, state: RoomEvents.legacy(try decoded(state)),
            timeline: TimelineBatch(events: try decoded(timeline), limited: edges.limited, prevBatch: edges.prevBatch, requestedLimit: edges.requestedLimit),
            receipts: [], accountData: [], hints: .none)
        let batch = try ServerOrderedBatch(room: room, events: timeline.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: SendHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
            }
        }
    }

    /// Fills `room`'s oldest gap with one bounded backward page of `events`, as a gap fill does.
    static func fillOldestGap(_ room: RoomId, with events: [UnreadEvent], in harness: SendHarness) async throws {
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .pagination, edges: .page)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                guard let gap = try txn.query(OldestGapProbe.ofRoom, room.rawValue).first?.gap else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no gap to fill"))
                }
                _ = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: .paginationResponse(end: nil, bound: .toBounded), in: &txn)
            }
        }
    }
}
