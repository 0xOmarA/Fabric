package import FabricCore
package import FabricStore

/// The relations of one room's events an agent may read (agent access 6.0; DC 8.4): an event's effective content
/// after edits, its reactions and a thread root's summary, as the timeline reads them, for the room the grant's
/// resolver returned.
///
/// An event is read only when the store holds it in this room: an event ID of another room (a room the grant may hide)
/// reads as unknown here, so the repository cannot be pointed past the room it was built for.
///
/// ```swift
/// let relations = account.room(RoomRelationsRepository.self, in: visible)
/// if case .inRoom(let groups) = try await relations.reactions(on: event) { ... }
/// ```
package struct RoomRelationsRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The account's readers.
    private let readers: ReaderPool

    /// The relations of `room`'s events over `scope`'s readers.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        readers = scope.readers
    }

    /// `event`'s effective content pointer.
    package func effectiveContent(of event: EventId) async throws(StoreFailure) -> RoomEventRead<EffectiveContentRead> {
        try await read(event) { snapshot throws(StoreFailure) in try RelationsRead.effectiveContent(of: event, in: snapshot) }
    }

    /// The reactions on `event`, grouped by key.
    package func reactions(on event: EventId) async throws(StoreFailure) -> RoomEventRead<[ReactionGroup]> {
        try await read(event) { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: event, in: snapshot) }
    }

    /// The summary of the thread rooted at `root`.
    package func threadSummary(of root: EventId) async throws(StoreFailure) -> RoomEventRead<ThreadSummaryRead> {
        try await read(root) { snapshot throws(StoreFailure) in try RelationsRead.threadSummary(of: root, in: snapshot) }
    }

    /// Runs `body` on one snapshot when the store holds `event` in this room.
    private func read<Value: Sendable>(
        _ event: EventId, _ body: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> RoomEventRead<Value> {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) -> RoomEventRead<Value> in
            guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event),
                reference.container == nid
            else {
                return .notInRoom
            }
            return .inRoom(try body(snapshot))
        }.value
    }
}
