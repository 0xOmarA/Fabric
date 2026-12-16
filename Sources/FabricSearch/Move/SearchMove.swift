package import FabricCore
package import FabricStore

/// The move of an existing account's messages into the search file, one step at a time
/// (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the walk goes one conversation at a time, newest message first: the conversations
/// the person has open or opens first, then one already started, then the rest by their last opening and their last
/// activity, newest first.
///
/// A step is one of:
/// - the first transaction on a new file: a `move_conversation` row for every conversation that holds events, listed
///   with one index seek per conversation, with its walk events counted (`to_move`, one range of `event_room_type` per
///   type) and the walk's start, one past the newest event of that snapshot (S0), so the walk never takes what came
///   after S0 (the live path's);
/// - one batch of `batchSize` events of one conversation, read in one store snapshot and handed to the writer, which
///   writes their records with the conversation's position in one search-file transaction;
/// - once every row is done, checkpoint the finish and record the file's salt in the store.
///
/// The step reads the move's state from the file each time, so a quit, a crash or a handover between steps continues
/// where the file says, and a new file (a new salt) starts again from its first transaction.
///
/// ```swift
/// let move = SearchMove(readers: readers, writer: liveIndex, me: account.userId)
/// while case .walked = try await move.step(first: [openRoom]) {}
/// ```
package struct SearchMove: Sendable {
    /// Events per batch.
    package static let batchSize = 256

    /// The store's readers.
    let readers: ReaderPool
    /// The search file's writer.
    let writer: any SearchMoveWriting
    /// The account's own user, whose sends seed the use facts.
    let me: UserId

    /// A move of the account of `me` over the store `readers` read, writing through `writer`.
    package init(readers: ReaderPool, writer: any SearchMoveWriting, me: UserId) {
        self.readers = readers
        self.writer = writer
        self.me = me
    }

    /// One step, with `first` (the open conversation, then those opened since) ahead of every other.
    package func step(first: [RoomId]) async throws(StoreFailure) -> SearchMoveStep {
        let state = try await writer.moveState()
        if state.moved {
            return .finished
        }
        guard state.begun else {
            let (starts, uses) = try await readers.read { snapshot throws(StoreFailure) in
                (try Self.starts(in: snapshot), try Self.openings(in: snapshot))
            }.value
            try await writer.beginMove(starts, uses: uses)
            return .begun(conversations: starts.count)
        }
        let pending = state.conversations.filter { !$0.value.done }
        if pending.isEmpty {
            return try await writer.finishMove() ? .finished : .waitingForCheckpoint
        }
        let next: RoomId?
        if let open = first.first(where: { pending[$0] != nil }) {
            next = open
        } else if let started = pending.filter({ $0.value.started }).keys.min(by: { $0.rawValue < $1.rawValue }) {
            next = started
        } else {
            next = try await readers.read { snapshot throws(StoreFailure) in try Self.firstInOrder(Set(pending.keys), in: snapshot) }.value
        }
        guard let conversation = next, let progress = pending[conversation] else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no conversation chosen for a pending search move"))
        }
        let me = me
        let batch = try await readers.read { snapshot throws(StoreFailure) in
            try Self.batch(of: conversation, below: progress.below, me: me, in: snapshot)
        }.value
        let work = try await writer.writeBatch(batch)
        return .walked(batch, work)
    }

    /// Every conversation that holds events, in room-number order, with its walk events below the snapshot's bound
    /// (one past its newest event) counted as the walk reads them.
    static func starts(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [SearchMoveStart] {
        guard let newest = try snapshot.query(SearchMoveSQL.newestEvent, NoBindings()).first?.event,
            let below = try? EventNid(newest + 1)
        else {
            return []
        }
        var starts: [SearchMoveStart] = []
        var after: Int64 = 0
        while let room = try snapshot.query(SearchMoveSQL.nextConversation, after).first {
            after = room.value
            if case .interned(let id) = try snapshot.identifier(of: room) {
                var toMove: Int64 = 0
                for type in MoveWalkQuery.types {
                    toMove += try snapshot.query(SearchMoveSQL.countBelow, Parameters(room, type, below.value)).first ?? 0
                }
                starts.append(SearchMoveStart(room: id, toMove: Int(toMove), below: below))
            }
        }
        return starts
    }

    /// The person's openings the store holds (`room_opened`, DC 16): the use facts R7 starts from.
    static func openings(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [SearchMoveUse] {
        var uses: [SearchMoveUse] = []
        for row in try snapshot.query(SearchMoveSQL.opened, NoBindings()) {
            if case .interned(let room) = try snapshot.identifier(of: row.room) {
                uses.append(.opened(room, atMs: row.milliseconds))
            }
        }
        return uses.sorted { $0.sortKey < $1.sortKey }
    }

    /// The first of `rooms` in the walk's order: the newest opening first, then the newest activity, then the rest by
    /// their identifier.
    static func firstInOrder(_ rooms: Set<RoomId>, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomId? {
        var opened: [RoomId: Int64] = [:]
        for row in try snapshot.query(SearchMoveSQL.opened, NoBindings()) {
            if case .interned(let id) = try snapshot.identifier(of: row.room), rooms.contains(id) {
                opened[id] = row.milliseconds
            }
        }
        var active: [RoomId: Int64] = [:]
        for row in try snapshot.query(SearchMoveSQL.activity, NoBindings()) {
            if case .interned(let id) = try snapshot.identifier(of: row.room), rooms.contains(id) {
                active[id] = row.milliseconds
            }
        }
        return rooms.min { lhs, rhs in
            Self.order(lhs, opened: opened[lhs], active: active[lhs]) < Self.order(rhs, opened: opened[rhs], active: active[rhs])
        }
    }

    /// A conversation's place in the walk, smallest first.
    static func order(_ room: RoomId, opened: Int64?, active: Int64?) -> SearchMoveOrderKey {
        SearchMoveOrderKey(opened: -(opened ?? Int64.min + 1), active: -(active ?? Int64.min + 1), room: room.rawValue)
    }

    /// The batch of `conversation` below `below`, with the newest send of `me` among its events as a use fact.
    static func batch(
        of conversation: RoomId, below: EventNid?, me: UserId, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> SearchMoveBatch {
        guard case .interned(let room) = try snapshot.lookup(conversation) else {
            return SearchMoveBatch(conversation: conversation, events: [], below: below, done: true)
        }
        var rows: [MoveWalkRow] = []
        for type in MoveWalkQuery.types {
            rows += try snapshot.query(MoveWalkQuery.below, Parameters(room, type, below?.value ?? Int64.max, Int64(batchSize + 1)))
        }
        rows.sort { $0.event > $1.event }
        let taken = rows.prefix(batchSize)
        var events: [EventId] = []
        for row in taken {
            if case .interned(let id) = try snapshot.identifier(of: row.event) {
                events.append(id)
            }
        }
        var uses: [SearchMoveUse] = []
        if case .interned(let own) = try snapshot.lookup(me), let newest = taken.filter({ $0.sender == own }).map(\.sent).max() {
            uses = [.sent(conversation, atMs: newest)]
        }
        return SearchMoveBatch(conversation: conversation, events: events, below: taken.last?.event ?? below, done: rows.count <= batchSize, uses: uses)
    }
}

extension SearchMoveUse {
    /// An order of use facts that does not depend on how the store listed them.
    var sortKey: String {
        switch self {
        case .opened(let room, let atMs): "o\(room.rawValue)\(atMs)"
        case .sent(let room, let atMs): "s\(room.rawValue)\(atMs)"
        }
    }
}

/// A conversation's place in the walk.
struct SearchMoveOrderKey: Comparable {
    /// The newest opening, negated, so newer sorts first.
    let opened: Int64
    /// The newest activity, negated.
    let active: Int64
    /// The identifier, last.
    let room: String

    /// Opening, then activity, then identifier.
    static func < (lhs: SearchMoveOrderKey, rhs: SearchMoveOrderKey) -> Bool {
        (lhs.opened, lhs.active, lhs.room) < (rhs.opened, rhs.active, rhs.room)
    }
}

/// What one step did.
package enum SearchMoveStep: Sendable, Equatable {
    /// The first transaction on a new file listed this many conversations.
    case begun(conversations: Int)
    /// One batch of one conversation.
    case walked(SearchMoveBatch, SearchMoveBatchWork)
    /// The walk ended. Another step must confirm the checkpoint or record the current file's salt.
    case waitingForCheckpoint
    /// The store records this file's move as complete.
    case finished
}

/// Whether the search file covers a scope (`docs/research/search-spec-proposal.md#the-search-engine-contract`, and the lead's rule of
/// 2026-11-17 14:02): every conversation the asker may see is done, or has no row because it was first seen after the
/// move began, and none has a coverage gap (an event evicted before its text reached the file).
package enum SearchMoveCoverage {
    /// Whether `state` covers `scope` as `visible` lets the asker see it, with `gaps` the conversations that have a
    /// coverage gap.
    package static func covers(_ scope: SearchScope, visible: SearchVisibility, state: SearchMoveState, gaps: Set<RoomId>) -> Bool {
        guard state.begun else {
            return false
        }
        let rooms: [RoomId]?
        switch (scope, visible) {
        case (.account, .everything): rooms = nil
        case (.account, .only(let seen)): rooms = Array(seen)
        case (.rooms(let scoped), .everything): rooms = Array(scoped.rooms)
        case (.rooms(let scoped), .only(let seen)): rooms = Array(scoped.rooms.intersection(seen))
        }
        guard let rooms else {
            return gaps.isEmpty && (state.moved || state.conversations.values.allSatisfy(\.done))
        }
        return rooms.allSatisfy { room in
            !gaps.contains(room) && (state.moved || state.conversations[room]?.done ?? true)
        }
    }
}
