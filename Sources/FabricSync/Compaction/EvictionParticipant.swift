package import FabricCore
package import FabricStore

/// A target outside FabricSync whose rows follow the events the compaction job deletes (DC 16; declared here, where
/// the job runs, implemented by FabricSearch, FabricNotify, FabricE2EE's decryption and the runtime's call history,
/// and wired by FabricRuntime, backbone G2 and 10.2).
///
/// Every method runs inside the compaction chunk's transaction, so the participant's rows leave in the same commit
/// as the events: no reader ever sees an evicted event's search document, decrypted payload or replay-guard row
/// without its event, or the event without its notification horizon moved. Each method has a default that does
/// nothing, so a participant implements only what it keeps.
///
/// ```swift
/// struct SearchEvictionParticipant: EvictionParticipant {
///     func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) { ... }
/// }
/// ```
package protocol EvictionParticipant: Sendable {
    /// Whether the range may be evicted now; PN refuses a range beside a gap whose notification gap fill is open
    /// (PN 1.7.3). Asked before anything of the range is written.
    func admits(_ candidate: EvictionCandidate, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool

    /// The events among `events` that no range may hold: EI holds undecryptable events in place, because no session
    /// is held to decrypt them when a later page brings them back (DC 16). The walk ends a range before such an event.
    func heldInPlace(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>

    /// The events among `events` this participant would keep in place until something it waits for has happened
    /// (FabricSearch: the search file holding the message's record). Unlike `heldInPlace`, a wait gives way: the walk
    /// keeps these events only while the store is within `CompactionPolicy.waitAllowancePercent` past its budget.
    func waitsInPlace(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>

    /// The events among `events` whose `event` row this participant still reads (a call's invite): such an event
    /// leaves the timeline with its range but keeps its row and everything derived from it.
    func pinnedRows(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>

    /// The events among `events` whose integer this participant's rows still name (a notification candidate not yet
    /// pruned): their `event_ref` row stays although the event row goes (DC 16 "Interning").
    func referencedIntegers(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Set<EventNid>

    /// Reads what this participant keeps of `deletion`'s events while their rows are still there, just before the chunk
    /// deletes them (FabricSearch's `search_kept` rows, from the event's own type and content version).
    func eventsWillBeDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure)

    /// Deletes this participant's rows of events whose `event` row the chunk deleted.
    func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure)

    /// Follows a range that left a room's main sequence; PN moves the room's notification horizon past it, so a
    /// re-paginated evicted event is never a notification candidate again (PN 1.7.3).
    func rangeEvicted(_ range: EvictedRange, in txn: inout WriteTransaction) throws(StoreFailure)

    /// One maintenance step of the participant's own tables (FabricSearch's FTS `merge`, DC 14.4), run once per
    /// compaction run; returns whether it did any work.
    func maintenanceStep(in txn: inout WriteTransaction) throws(StoreFailure) -> MaintenanceStep

    /// Deletes at most `chunk.limit` of the participant's rows of a forgotten room that name no event by integer and so
    /// never come with `eventsDeleted` (PN's history records, kept by event ID, those of messages evicted long before
    /// included); returns how many it deleted, none once the room has no such row left. The forgotten-rooms phase asks
    /// after a whole pass found no event of the room left and before the room's timeline goes, chunk after chunk, so
    /// the room stays waiting until these rows are gone and no chunk deletes more than its row bound (Law 11, DC 17).
    func forgottenRoomRowsDeleted(_ chunk: ForgottenRoomChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int

    /// Deletes at most `chunk.limit` of the participant's rows that are kept by count rather than by event, the oldest
    /// first, beyond the share of `chunk.budget` they may take (PN's history records and suppressed rings, which outlive
    /// their events); returns how many it deleted. The pruning phase asks every run, with the budget in force, so such
    /// rows shrink with the budget as events do and the store's residue scales with it (DC 16 "Store budget").
    func budgetTrimmed(_ chunk: BudgetTrimChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int
}

extension EvictionParticipant {
    /// Admits every range.
    package func admits(_ candidate: EvictionCandidate, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        true
    }

    /// Holds nothing in place.
    package func heldInPlace(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>
    {
        []
    }

    /// Waits for nothing.
    package func waitsInPlace(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>
    {
        []
    }

    /// Pins nothing.
    package func pinnedRows(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>
    {
        []
    }

    /// References nothing.
    package func referencedIntegers(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Set<EventNid>
    {
        []
    }

    /// Keeps nothing of events about to go.
    package func eventsWillBeDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Keeps no rows of events.
    package func eventsDeleted(_ deletion: EventDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Keeps nothing that follows the timeline.
    package func rangeEvicted(_ range: EvictedRange, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Has no maintenance.
    package func maintenanceStep(in txn: inout WriteTransaction) throws(StoreFailure) -> MaintenanceStep {
        .nothingToDo
    }

    /// Keeps no rows of a room apart from its events.
    package func forgottenRoomRowsDeleted(_ chunk: ForgottenRoomChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        0
    }

    /// Keeps no rows by count.
    package func budgetTrimmed(_ chunk: BudgetTrimChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        0
    }
}

/// One chunk's share of a forgotten room's participant rows: the room and the most rows the chunk may delete.
package struct ForgottenRoomChunk: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its integer.
    package let roomNid: RoomNid
    /// The most rows to delete (at least one: a chunk with no rows left does not ask).
    package let limit: Int

    /// A chunk from its parts.
    package init(room: RoomId, roomNid: RoomNid, limit: Int) {
        self.room = room
        self.roomNid = roomNid
        self.limit = limit
    }
}

/// One pruning chunk's trim of the rows kept by count: the budget in force and the most rows the chunk may delete.
package struct BudgetTrimChunk: Sendable, Equatable {
    /// The store budget of the run (the user's, or the policy's fixed one).
    package let budget: StoreBytes
    /// The most rows to delete (at least one: a chunk with no rows left does not ask).
    package let limit: Int

    /// A chunk from its parts.
    package init(budget: StoreBytes, limit: Int) {
        self.budget = budget
        self.limit = limit
    }
}

/// A range the eviction is about to remove, as participants are asked about it.
package struct EvictionCandidate: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its integer.
    package let roomNid: RoomNid
    /// What sits right before the range in the main sequence.
    package let olderNeighbour: EvictionNeighbour

    /// A candidate from its parts.
    package init(room: RoomId, roomNid: RoomNid, olderNeighbour: EvictionNeighbour) {
        self.room = room
        self.roomNid = roomNid
        self.olderNeighbour = olderNeighbour
    }
}

/// The item right before an evicted range: the gap that would take over the range's token, or anything else.
package enum EvictionNeighbour: Sendable, Equatable {
    /// A gap, which keeps its ID and takes the range's boundary token (DC 7.3 "never beside an existing gap").
    case gap(GapID)
    /// An event, a boundary, or the start of the sequence: the range gets a gap of its own.
    case noGap
}

/// A range that left a room's main sequence (DC 16).
package struct EvictedRange: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its integer.
    package let roomNid: RoomNid
    /// The key of the oldest kept item after the range: every event a later page brings back sorts below it.
    package let keptFrom: OrderKey
    /// The newest key the range held.
    package let newestEvicted: OrderKey

    /// A range from its parts.
    package init(room: RoomId, roomNid: RoomNid, keptFrom: OrderKey, newestEvicted: OrderKey) {
        self.room = room
        self.roomNid = roomNid
        self.keptFrom = keptFrom
        self.newestEvicted = newestEvicted
    }
}

/// Events whose `event` rows a compaction chunk deleted.
package struct EventDeletion: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its integer.
    package let roomNid: RoomNid
    /// The events.
    package let events: [EventNid]
    /// Why they went.
    package let cause: DeletionCause

    /// A deletion from its parts.
    package init(room: RoomId, roomNid: RoomNid, events: [EventNid], cause: DeletionCause) {
        self.room = room
        self.roomNid = roomNid
        self.events = events
        self.cause = cause
    }
}

/// Why a compaction chunk deleted events.
package enum DeletionCause: Sendable, Equatable {
    /// Store budget eviction: the server still holds the events and a later page brings them back; undecryptable
    /// events are never among them (DC 16).
    case eviction
    /// The user forgot the room (DC 16 "Forgotten rooms"): every non-state event goes, undecryptable ones too.
    case forgottenRoom
}

/// What a participant's maintenance step did.
package enum MaintenanceStep: Sendable, Equatable {
    /// It changed something.
    case worked
    /// It had nothing to do.
    case nothingToDo
}
