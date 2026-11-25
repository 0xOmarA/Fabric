package import FabricCore
package import FabricStore

/// What the move needs from the search file's writer (`docs/research/search-spec-proposal.md#the-search-engine-contract`, 2 and 7): the
/// file's move state, the move's first transaction, and one batch at a time, each on the file's one serial writer
/// (`SearchFileLiveIndex`), so a batch and a live drain never write the file at once.
///
/// ASSUMED until the writer's planner entry lands (`search-writer` has none at 6df1843ff); the writer's author confirms
/// each:
/// 1. `writeBatch` plans each event from what the store holds now, as `SearchOutboxDrain.planUpsert` plans an outbox
///    row (an edit, a redaction, a key that arrived, all decided from the store's present state), analyses it, and
///    writes its record, the batch's use facts, the conversation's `move_conversation` row and `buildCursor` in ONE
///    search-file transaction.
/// 2. `beginMove` writes the rows (`below_event` and `to_move` from each `SearchMoveStart`, `moved` 0, `done` 0) and the
///    seeded use facts in ONE transaction, the first on the file; a batch adds its `events.count` to its row's `moved`.
/// 3. Both run on the file's one serial writer (`SearchFileLiveIndex`, as `refreshForms` does), so no live drain
///    writes the file between a batch's planning and its commit.
/// 4. `moveState` reads the rows and the salt from the file, and `moved` from the store's `SearchStateKey.moved`; the
///    move calls `finishMove` once every row is done, and the writer records `moved` after a checkpoint.
/// 5. An event the batch names that the store no longer holds, or that is not searchable now, is skipped, not an
///    error; an event already current in the file counts as `unchanged`.
/// 6. A damaged page (`StoreFailure.io(code: 8202)`) fails the call; the caller starts a new file (new salt) and the
///    move begins again.
/// The tests drive the move through a stand-in of this protocol (`RecordingMoveWriter`), named as such.
package protocol SearchMoveWriting: Sendable {
    /// What the file holds of the move now.
    func moveState() async throws(StoreFailure) -> SearchMoveState
    /// The move's first transaction on this file: one `move_conversation` row per conversation, nothing walked yet, and
    /// the use facts the store already knows (the person's openings, R7).
    func beginMove(_ conversations: [SearchMoveStart], uses: [SearchMoveUse]) async throws(StoreFailure)
    /// One batch of a conversation's walk, in one search-file transaction.
    func writeBatch(_ batch: SearchMoveBatch) async throws(StoreFailure) -> SearchMoveBatchWork
    /// Checkpoints the finished walk and records its salt. False means the step must retry.
    func finishMove() async throws(StoreFailure) -> Bool
}

/// The move's state in one search file.
package struct SearchMoveState: Sendable, Equatable {
    /// The file's salt: a new file, a new salt, a new move.
    package let salt: [UInt8]
    /// The `move_conversation` rows.
    package let conversations: [RoomId: SearchMoveProgress]
    /// Whether the store's `SearchStateKey.moved` names this file's salt.
    package let moved: Bool

    /// A state from its parts.
    package init(salt: [UInt8], conversations: [RoomId: SearchMoveProgress], moved: Bool) {
        self.salt = salt
        self.conversations = conversations
        self.moved = moved
    }

    /// Whether the move's first transaction ran on this file.
    package var begun: Bool { moved || !conversations.isEmpty }

    /// How far the file is built ("Still preparing search: N% …", spec 4.2): the `indexed` documents the file holds
    /// now, over those and the walk events still to move; nil once moved or before the move began. Messages written
    /// while the walk runs (live ones, and older ones history brings) are searchable and count, as the walk's do (A138:
    /// counting only the walk said "0% searchable" over a thousand results); a done row has nothing left to move (an
    /// event evicted or redacted since S0 is never handed over), and no row more than it counted.
    package func preparing(indexed: Int) -> SearchPreparing? {
        guard begun, !moved else {
            return nil
        }
        let left = conversations.values.reduce(0) { $0 + ($1.done ? 0 : max(0, $1.toMove - $1.moved)) }
        return SearchPreparing(searchable: indexed, total: indexed + left)
    }
}

/// One conversation of the move's first transaction, read in its snapshot (S0, `docs/research/search-spec-proposal.md#the-search-engine-contract` section
/// 1). The move counts each conversation's walk events when it begins (`to_move`); each batch adds the events it hands
/// over (`moved`), so `moved` reaches `to_move` as its walk ends, unless events were evicted or redacted after S0.
/// Both use one unit, the walk's events (`MoveWalkQuery`), so the writer never repeats the walk's rule.
package struct SearchMoveStart: Sendable, Hashable {
    /// The conversation.
    package let room: RoomId
    /// Its walk events below `below` in S0: what its walk will hand over.
    package let toMove: Int
    /// Where its walk starts: one past the newest event S0 holds (in any conversation), written as the row's
    /// `below_event`, so the first batch takes nothing that arrived after S0: that is the live path's.
    package let below: EventNid

    /// A start from its parts.
    package init(room: RoomId, toMove: Int, below: EventNid) {
        self.room = room
        self.toMove = toMove
        self.below = below
    }
}

/// One `move_conversation` row.
package struct SearchMoveProgress: Sendable, Hashable {
    /// The store's event number the walk continues below (from the first transaction on, S0's bound).
    package let below: EventNid?
    /// Whether the walk found nothing below its position.
    package let done: Bool
    /// The walk events counted at the start (`to_move`).
    package let toMove: Int
    /// The walk events its batches handed over (`moved`).
    package let moved: Int

    /// A row from its parts.
    package init(below: EventNid?, done: Bool, toMove: Int, moved: Int) {
        self.below = below
        self.done = done
        self.toMove = toMove
        self.moved = moved
    }

    /// Whether a batch of its walk was handed over.
    package var started: Bool { moved > 0 }
}

/// One batch of a conversation's walk.
package struct SearchMoveBatch: Sendable, Equatable {
    /// The conversation.
    package let conversation: RoomId
    /// Its events, newest first, as the store numbers them in the batch's snapshot.
    package let events: [EventId]
    /// The position after the batch: the lowest event number read.
    package let below: EventNid?
    /// Whether nothing is left below `below`.
    package let done: Bool
    /// The use facts of the batch's events: the person's newest own send among them (R7).
    package let uses: [SearchMoveUse]

    /// A batch from its parts.
    package init(conversation: RoomId, events: [EventId], below: EventNid?, done: Bool, uses: [SearchMoveUse] = []) {
        self.conversation = conversation
        self.events = events
        self.below = below
        self.done = done
        self.uses = uses
    }
}

/// A use fact the move seeds from what the store already holds (the lead's decision of 2026-11-17 12:26): the writer
/// records each as its own `UseEvent` (`.openedConversation`, `.sent`). Declared here, beside the seam, because the move
/// runs above the engine module and cannot name the engine's types (backbone G10).
package enum SearchMoveUse: Sendable, Hashable {
    /// The person opened the conversation at `atMs` (`room_opened.opened_ms`, DC 16).
    case opened(RoomId, atMs: Int64)
    /// The person sent a message in the conversation at `atMs` (its `origin_server_ts`).
    case sent(RoomId, atMs: Int64)
}

/// What writing one batch cost and did.
package struct SearchMoveBatchWork: Sendable, Hashable {
    /// Records written or replaced.
    package let written: Int
    /// Events whose record was already current.
    package let unchanged: Int
    /// Virtual-machine steps of the batch's statements.
    package let statementSteps: Int64

    /// Work from its parts.
    package init(written: Int, unchanged: Int, statementSteps: Int64) {
        self.written = written
        self.unchanged = unchanged
        self.statementSteps = statementSteps
    }
}
