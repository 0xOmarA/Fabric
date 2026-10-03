internal import FabricCore
internal import FabricStore

/// One item of a sequence as the merge sees it.
struct SlotItem: Sendable, Equatable {
    /// The sequence.
    let sequence: SequenceID
    /// The item's key.
    let order: OrderKey
    /// What occupies the slot.
    let content: SlotContent

    /// The gap in this slot, if it holds one.
    var gap: GapID? {
        switch content {
        case .gap(let gap): gap
        case .event, .boundary: nil
        }
    }

    /// The event in this slot, if it holds one.
    var event: EventNid? {
        switch content {
        case .event(let event): event
        case .gap, .boundary: nil
        }
    }
}

/// What occupies an order slot (`timeline_item.kind` with its column).
enum SlotContent: Sendable, Equatable {
    /// An event.
    case event(EventNid)
    /// A gap.
    case gap(GapID)
    /// A boundary.
    case boundary(TimelineBoundary)
}

/// Where an item sits: its sequence, the sequence's role and its key.
struct SlotPosition: Sendable, Equatable {
    /// The sequence.
    let sequence: SequenceID
    /// Main or island.
    let role: SequenceRole
    /// The key.
    let order: OrderKey
}

/// A `timeline_gap` row.
struct GapRecord: Sendable, Equatable {
    /// The gap.
    let id: GapID
    /// Its sequence.
    let sequence: SequenceID
    /// The tokens.
    let tokens: GapTokens
    /// Why it exists.
    let cause: GapCause
    /// Its fill state, kept by the merge.
    let fill: GapFillState
    /// Failed fill attempts.
    let attempts: Int64
    /// The commit that created it.
    let createdCommit: Int64
}

/// The tokens of a gap; at least one is present (the table's `CHECK`).
struct GapTokens: Sendable, Equatable {
    /// `backward_token`: `dir=b` from the newer side.
    let backward: PaginationToken?
    /// `forward_token`: `dir=f` from the older side.
    let forward: PaginationToken?
}

/// `timeline_gap.fill` with the failure that only `retrying` carries.
enum GapFillState: Sendable, Equatable {
    /// No fill running.
    case idle
    /// Retried after this failure.
    case retrying(failure: String)
    /// The server cannot fill it.
    case unavailable
}

/// The timeline columns of `room_meta` (DC 3.2, 6.8).
struct RoomTimelineMeta: Sendable, Equatable {
    /// The membership epoch new sequences record.
    let membershipEpoch: Int64
    /// The live end.
    let liveEnd: RoomLiveEnd
}

/// Items decode from the neighbour and end queries.
extension SlotItem: SQLRowDecodable {
    /// Decodes `sequence_id, order_key, kind, event_nid, gap_id, boundary`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        order = try row.orderKey(1)
        content = try SlotContent(row: row, kindColumn: 2)
    }
}

/// Item contents decode from `kind` and the column it selects.
extension SlotContent {
    /// Decodes the kind column and the three columns after it; the table's `CHECK`s make the present column
    /// follow the kind, so a mismatch is `corruptRow`.
    init(row: borrowing RowCursor, kindColumn: Int32) throws(StoreFailure) {
        switch try row.code(ItemKind.self, kindColumn) {
        case .event: self = .event(try row.eventNid(kindColumn + 1))
        case .gap: self = .gap(try row.gapID(kindColumn + 2))
        case .boundary: self = .boundary(try row.code(TimelineBoundary.self, kindColumn + 3))
        }
    }
}

/// Positions decode from the position queries.
extension SlotPosition: SQLRowDecodable {
    /// Decodes `sequence_id, order_key, role`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        order = try row.orderKey(1)
        role = try row.code(SequenceRole.self, 2)
    }
}

/// Gap records decode from `timeline_gap` rows.
extension GapRecord: SQLRowDecodable {
    /// Decodes `gap_id, sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure,
    /// created_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        id = try row.gapID(0)
        sequence = try row.sequenceID(1)
        tokens = GapTokens(backward: try row.paginationToken(2), forward: try row.paginationToken(3))
        cause = try row.code(GapCause.self, 4)
        fill = try GapFillState(code: try row.code(GapFill.self, 5), failure: try row.optionalText(7), row: row)
        attempts = try row.int64(6)
        createdCommit = try row.int64(8)
    }
}

/// The fill state against its two columns.
extension GapFillState {
    /// The state from its code and `last_failure`, which is present exactly for `retrying`.
    fileprivate init(code: GapFill, failure: String?, row: borrowing RowCursor) throws(StoreFailure) {
        switch (code, failure) {
        case (.idle, .none): self = .idle
        case (.retrying, .some(let failure)): self = .retrying(failure: failure)
        case (.unavailable, .none): self = .unavailable
        case (.idle, .some), (.retrying, .none), (.unavailable, .some): throw row.failure(7, .outOfRange)
        }
    }

    /// The `fill` code.
    var code: GapFill {
        switch self {
        case .idle: .idle
        case .retrying: .retrying
        case .unavailable: .unavailable
        }
    }

    /// The `last_failure` column.
    var failure: String? {
        switch self {
        case .retrying(let failure): failure
        case .idle, .unavailable: nil
        }
    }
}

/// The live columns decode from `room_meta`.
extension RoomTimelineMeta: SQLRowDecodable {
    /// Decodes `membership_epoch, live_state, live_epoch`; `live_epoch` is present exactly when continuous.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membershipEpoch = try row.int64(0)
        switch (try row.code(LiveState.self, 1), try row.optionalInt64(2)) {
        case (.continuous, .some(let epoch)): liveEnd = .continuous(epoch: epoch)
        case (.sealed, .none): liveEnd = .sealed
        case (.continuous, .none), (.sealed, .some): throw row.failure(2, .outOfRange)
        }
    }
}

/// Pagination tokens read from gap rows.
extension RowCursor {
    /// The pagination token at `index`, or `nil` for `NULL`; stored text that no longer validates is
    /// `corruptRow(.outOfRange)`.
    func paginationToken(_ index: Int32) throws(StoreFailure) -> PaginationToken? {
        guard let text = try optionalText(index) else {
            return nil
        }
        do {
            return try PaginationToken(text)
        } catch {
            throw failure(index, .outOfRange)
        }
    }
}
