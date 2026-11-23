package import FabricAPI
package import FabricCore
internal import FabricE2EE

/// The history of public conversations the user has not joined (owner 2026-11-22, question 5).
///
/// The specification lets anyone read every event of a room whose `m.room.history_visibility` is `world_readable`,
/// without joining (`history_visibility` "world_readable": "All events while this is the m.room.history_visibility value
/// may be shared by any participating homeserver with anyone, regardless of whether they have ever joined the room"),
/// through the same `/messages` a member pages with. Any other visibility (`shared`, the `public_chat` preset's, among
/// them) answers `M_FORBIDDEN` to someone not in the room, and the server's own search covers only joined rooms. These
/// reads are plain GETs: no membership, receipt, typing notice or presence is sent, so nobody else can see them.
extension DirectoryReader {
    /// Every room of `server`'s directory (the user's own when absent) whose history anyone may read, paging the whole
    /// directory `pageSize` rooms at a time; spaces are left out (they hold no messages). Stops after `maximumPages` pages
    /// so a directory that keeps answering a next page cannot loop.
    package func worldReadableRooms(
        server: ServerName? = nil, pageSize: Int64 = 100, maximumPages: Int = 100, trace: TraceID = .random()
    ) async throws(NetworkFailure) -> [PublicRoom] {
        var rooms: [PublicRoom] = []
        var since: String?
        var seenTokens: Set<String> = []
        for _ in 0..<maximumPages {
            let page = try await publicRooms(PublicRoomsQuery(search: nil, server: server, limit: pageSize, since: since), trace: trace)
            rooms += page.rooms.filter { $0.worldReadable && $0.roomType != "m.space" }
            guard let next = page.next, seenTokens.insert(next).inserted else {
                break
            }
            since = next
        }
        return rooms
    }

    /// One page of `room`'s history older than `from` (from its newest event when nil), at most `limit` events, read by
    /// someone not in the room. The events come newest first, as `/messages` backwards gives them; `older` is the token
    /// of the next older page, nil once the beginning of the room is reached. A room the user may not read is the
    /// server's `M_FORBIDDEN`.
    package func outsiderHistory(
        _ room: RoomId, from: PaginationToken?, limit: Int64 = 250, trace: TraceID = .random()
    ) async throws(NetworkFailure) -> OutsiderHistoryPage {
        let options = Self.options(trace: trace, remote: nil, caching: .off)
        let response = try await sender.read(GetRoomEvents(roomId: room, dir: .b, from: from, limit: limit), scope: device.scope, options: options).value
        let older: PaginationToken? =
            if response.chunk.isEmpty { nil } else { response.end.flatMap { try? PaginationToken($0) } }
        return OutsiderHistoryPage(events: response.chunk, newest: try? PaginationToken(response.start), older: older)
    }
}

extension DirectoryReader {
    /// The current state of `room`, read by someone not in it; a room the user may not read is the server's
    /// `M_FORBIDDEN`.
    package func outsiderState(_ room: RoomId, trace: TraceID = .random()) async throws(NetworkFailure) -> [ReceivedEvent] {
        try await sender.read(GetRoomState(roomId: room), scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off)).value
    }
}

/// One page of a room's history as someone outside it reads it.
package struct OutsiderHistoryPage: Sendable, Equatable {
    /// The events, newest first.
    package let events: [ReceivedEvent]
    /// The token where the page started: for a page read from the live end, the token above the room's newest event.
    package let newest: PaginationToken?
    /// The token of the next older page; nil once the beginning of the room is reached.
    package let older: PaginationToken?

    /// A page of its parts.
    package init(events: [ReceivedEvent], newest: PaginationToken?, older: PaginationToken?) {
        self.events = events
        self.newest = newest
        self.older = older
    }
}
