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
/// was planned: a reset or a non-contiguous batch in between leaves the list as it is and the send plans again.
///
/// ```swift
/// try MemberListApply.apply(events, room: room, fetch: fetch, in: &txn)
/// ```
enum MemberListApply {
    /// Writes `events` and completes the member list, when the room is still as the fetch captured it.
    static func apply(_ events: [ReceivedEvent], room: RoomId, fetch: MemberFetch, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        guard try MemberCapture.read(nid, in: txn) == fetch.capture else {
            return
        }
        let commit = try PendingCommit.read(in: txn)
        let context = StateWriteContext(
            room: room, nid: nid, commit: commit, rules: try StateValidationRules.stored(room: nid, in: txn),
            protection: .streamWins(issuedAt: fetch.issuedAt), arrival: .fetchedById, evidence: .stateEndpointEvent)
        for event in events {
            guard case .valid(let valid, _) = event.event, valid.room == room, valid.type.rawValue == StateTypes.member,
                case .item(let item) = StateItem.reading(event.event, room: room)
            else {
                continue
            }
            _ = try RoomStateWriter.write(item, as: .snapshot, context: context, in: &txn)
        }
        try RoomMetaStore.updateMemberCoverage(.complete(asOf: commit), commit: commit, room: room, nid: nid, in: &txn)
    }
}
