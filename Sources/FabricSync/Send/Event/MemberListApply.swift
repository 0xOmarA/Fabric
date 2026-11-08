internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Applies the answer of a send's `fetchMembers` (DC 9.3, 12.4; C17, C85): every member event of the room is
/// written as current state with the stream-wins rule (a key the stream wrote after the request was issued keeps
/// the stream's value), and the room's member list becomes complete, so EI's recipients include every member.
///
/// The answer is applied only while the room's `room_epoch` and `live_gap_seq` are what they were when the fetch
/// was planned and its member coverage was last written before then (`MemberCapture.admits`): a reset, a non-contiguous
/// batch, another read that completed the list or a delta that showed it stale in between leaves the list as it is and
/// the send plans again.
///
/// ```swift
/// try MemberListApply.apply(events, room: room, fetch: fetch, in: &txn)
/// ```
enum MemberListApply {
    /// Writes `events` and completes the member list, when the room is still as the fetch captured it.
    static func apply(_ events: [ReceivedEvent], room: RoomId, fetch: MemberFetch, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        guard try MemberCapture.admits(fetch.capture, issuedAt: fetch.issuedAt, room: nid, in: txn) else {
            return
        }
        try write(events.map(\.event), room: room, nid: nid, issuedAt: fetch.issuedAt, in: &txn)
        try complete(room: room, nid: nid, in: &txn)
    }

    /// Writes the member events of `room` among `events` as current state with the stream-wins rule: a key the stream
    /// wrote after `issuedAt` keeps the stream's value. Every other event is skipped. `sync.loadMembers` writes its
    /// parts with it (DC 9.3).
    static func write(_ events: [Decoded<TimelineEvent>], room: RoomId, nid: RoomNid, issuedAt: CommitSeq, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let context = StateWriteContext(
            room: room, nid: nid, commit: try PendingCommit.read(in: txn), rules: try StateValidationRules.stored(room: nid, in: txn),
            protection: .streamWins(issuedAt: issuedAt), arrival: .fetchedById, evidence: .stateEndpointEvent)
        for event in events {
            guard case .valid(let valid, _) = event, valid.room == room, valid.type.rawValue == StateTypes.member,
                case .item(let item) = StateItem.reading(event, room: room)
            else {
                continue
            }
            _ = try RoomStateWriter.write(item, as: .snapshot, context: context, in: &txn)
        }
    }

    /// Marks `room`'s member list complete as of this transaction's commit.
    static func complete(room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let commit = try PendingCommit.read(in: txn)
        try RoomMetaStore.updateMemberCoverage(.complete(asOf: commit), commit: commit, room: room, nid: nid, in: &txn)
    }
}
