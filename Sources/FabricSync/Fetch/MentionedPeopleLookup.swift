package import FabricCore
internal import FabricStore

/// The lookup of people a shown message mentions and the store knows nothing of (owner report R14: a mention of a
/// colleague whose member event the Mac had not loaded showed their address while every other pill showed a name).
///
/// It asks only the account's own homeserver, and only for the person's member state in the room, through the
/// resolution of unknown senders (`SenderLookups`, `ResolveSendersKind`): one `GET /members` for a room of at most 500
/// members, else `GET /rooms/{roomId}/state/m.room.member/{userId}?format=event` for each person, so the people of one
/// page cost as few requests as the server allows. Each person is queued once per room and their outcome kept
/// (`sender_lookup`: resolved or not a member), so no draw or scroll asks again. A room whose member list is complete
/// asks nothing: the person is not a member. It never asks for a profile, which would have the server ask another
/// server because someone looked at a message. The answer lands as the room's state (or display knowledge), marks the
/// person's membership, and the views that mention them read again.
extension EventLoader {
    /// Queues the lookup of each of `people` mentioned in `room` that the store knows nothing of, once.
    package func resolveMentioned(_ people: [UserId], in room: RoomId, trace: TraceID) async {
        guard let lookups, !people.isEmpty else {
            return
        }
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: time.continuousNow)
        _ = try? await writer.write(.pagination(trace, .focus), context: context) { txn throws(StoreFailure) in
            try SenderLookups(creator: lookups).queue(senders: people, room: room, trace: trace, in: &txn)
        }
    }
}
