package import FabricAPI
package import FabricCore
internal import FabricE2EE

/// Peeking into a world-readable room without joining it (`peeking_events.yaml`, `room_initial_sync.yaml`,
/// `room_previews.md`, DC 9.9).
///
/// The first read asks the room's `initialSync` for its recent events and state in one answer. A server that does
/// not serve that deprecated endpoint answers `M_UNRECOGNIZED` or 404, and the peek then reads the same two things
/// through `/messages` and `/state`, which every server serves to a user who may see a world-readable room, and so
/// does a server that refuses a guest `initialSync` (`M_GUEST_ACCESS_FORBIDDEN`) although the specification lists it
/// among the guest endpoints; tuwunel answers a guest's `initialSync` with 200 (EI T6), so there the first read
/// serves. A room
/// the user may not see is the server's `M_FORBIDDEN`, not a peek of nothing. Later events come from `/events`
/// with the `end` token of the previous read; a peek read through `/messages` has no such token (its tokens are
/// for paging back through history), so it ends there and the preview shows a snapshot.
extension DirectoryReader {
    /// The newest `limit` events and the state of `room`, for a user who is not a member.
    package func peek(_ room: RoomId, limit: Int64 = 30, trace: TraceID = .random()) async throws(NetworkFailure) -> RoomPeek {
        let options = Self.options(trace: trace, remote: nil, caching: .off)
        do {
            let response = try await sender.read(RoomInitialSync(roomId: room), scope: device.scope, options: options).value
            return RoomPeek(events: response.messages?.chunk ?? [], state: response.state ?? [], end: response.messages?.end)
        } catch .rejected(.unrecognized, status: _) {
            return try await peekThroughHistory(room, limit: limit, options: options)
        } catch .rejected(.notFound, status: 404) {
            return try await peekThroughHistory(room, limit: limit, options: options)
        } catch .rejected(.guestAccessForbidden, status: _) {
            return try await peekThroughHistory(room, limit: limit, options: options)
        }
    }

    /// The events that arrived after `token`, as `/events?room_id=` shows them to a user who is not a member.
    /// The server holds the request open for `wait` when nothing new has arrived.
    package func peekNext(_ room: RoomId, after token: String, wait: Duration, trace: TraceID = .random()) async throws(NetworkFailure) -> RoomPeek {
        let options = Self.options(trace: trace, remote: nil, caching: .off)
        let response = try await sender.read(PeekEvents(roomId: room, from: token, serverTimeout: wait), scope: device.scope, options: options).value
        return RoomPeek(events: response.chunk ?? [], state: [], end: response.end)
    }

    /// The same two things as `initialSync`, read through `/messages` backwards from the live end and `/state`.
    private func peekThroughHistory(_ room: RoomId, limit: Int64, options: ReadOptions) async throws(NetworkFailure) -> RoomPeek {
        let history = try await sender.read(GetRoomEvents(roomId: room, dir: .b, limit: limit), scope: device.scope, options: options).value
        let state = try await sender.read(GetRoomState(roomId: room), scope: device.scope, options: options).value
        return RoomPeek(events: history.chunk.reversed(), state: state, end: nil)
    }
}
