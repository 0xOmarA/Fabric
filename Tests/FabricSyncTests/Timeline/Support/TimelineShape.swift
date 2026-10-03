import FabricCore
import FabricStore
import FabricSync

/// A room's persisted order reduced to what the tests compare: main first, then islands in creation order;
/// events as server positions, gaps with their tokens as positions and their cause.
struct TimelineShape: Equatable, CustomStringConvertible {
    /// The sequences.
    var sequences: [ShapeSequence]

    /// The main sequence's items (empty when the room has none).
    var main: [ShapeItem] {
        sequences.first { $0.role == .main }?.items ?? []
    }

    /// The islands' items.
    var islands: [[ShapeItem]] {
        sequences.filter { $0.role == .island }.map(\.items)
    }

    /// One line per sequence, such as `main: [gap(b5,f-,limitedSync) e5 e6]`.
    var description: String {
        sequences.map { sequence in
            "\(sequence.role == .main ? "main" : "island"): [\(sequence.items.map(\.description).joined(separator: " "))]"
        }.joined(separator: "\n")
    }
}

/// One sequence of a shape.
struct ShapeSequence: Equatable {
    /// Main or island.
    let role: SequenceRole
    /// Its items, oldest first.
    var items: [ShapeItem]
}

/// One item of a shape.
enum ShapeItem: Equatable, CustomStringConvertible {
    /// The event at this server position.
    case event(Int)
    /// A gap.
    case gap(ShapeGap)
    /// A boundary.
    case boundary(TimelineBoundary)

    /// The event's position, if this is an event.
    var event: Int? {
        if case .event(let index) = self { index } else { nil }
    }

    /// The gap, if this is a gap.
    var gap: ShapeGap? {
        if case .gap(let gap) = self { gap } else { nil }
    }

    /// `e<i>`, `gap(b<i>,f<i>,cause)` or the boundary's name.
    var description: String {
        switch self {
        case .event(let index): "e\(index)"
        case .gap(let gap): "gap(b\(gap.backward.map(String.init) ?? "-"),f\(gap.forward.map(String.init) ?? "-"),\(gap.cause))"
        case .boundary(let boundary): "\(boundary)"
        }
    }
}

/// A gap of a shape; tokens are server positions.
struct ShapeGap: Equatable {
    /// The backward token's position.
    var backward: Int?
    /// The forward token's position.
    var forward: Int?
    /// The cause.
    var cause: GapCause
}

/// A shape read from the store with the gap IDs at each position, so a test can name a gap to the merge.
struct StoredShape {
    /// The shape.
    let shape: TimelineShape
    /// The gap ID of each gap item, by sequence and item index.
    let gapIDs: [[GapID?]]

    /// Every gap with where it is.
    var gaps: [StoredGap] {
        shape.sequences.indices.flatMap { sequence in
            shape.sequences[sequence].items.indices.compactMap { index -> StoredGap? in
                guard let gap = shape.sequences[sequence].items[index].gap, let id = gapIDs[sequence][index] else {
                    return nil
                }
                return StoredGap(id: id, sequence: sequence, index: index, gap: gap)
            }
        }
    }
}

/// A gap read from the store.
struct StoredGap {
    /// Its ID.
    let id: GapID
    /// The index of its sequence in the shape.
    let sequence: Int
    /// Its index in the sequence.
    let index: Int
    /// Its tokens and cause.
    let gap: ShapeGap
}

/// Reads a room's shape inside a transaction.
enum ShapeReader {
    /// The room's sequences and items.
    static func read(_ room: RoomId, tag: String, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> StoredShape {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return StoredShape(shape: TimelineShape(sequences: []), gapIDs: [])
        }
        let rows = try txn.query(ShapeQuery.items, roomNid)
        var sequences: [ShapeSequence] = []
        var gapIDs: [[GapID?]] = []
        var lastSequence: Int64?
        for row in rows {
            if row.sequence != lastSequence {
                sequences.append(ShapeSequence(role: row.role, items: []))
                gapIDs.append([])
                lastSequence = row.sequence
            }
            sequences[sequences.count - 1].items.append(try row.item(tag: tag))
            gapIDs[gapIDs.count - 1].append(row.gapID)
        }
        return StoredShape(shape: TimelineShape(sequences: sequences), gapIDs: gapIDs)
    }

    /// The room's `live_gap_seq`.
    static func liveGapSeq(_ room: RoomId, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return -1
        }
        return try txn.query(LiveGapSeqQuery.ofRoom, roomNid).first?.value ?? -1
    }
}

/// One row of the shape query.
struct ShapeRow: SQLRowDecodable, Sendable {
    /// The sequence's rowid.
    let sequence: Int64
    /// Its role.
    let role: SequenceRole
    /// The item kind.
    let kind: ItemKind
    /// The event ID text of an event item.
    let eventID: String?
    /// The gap of a gap item.
    let gapID: GapID?
    /// Its backward token text.
    let backward: String?
    /// Its forward token text.
    let forward: String?
    /// Its cause.
    let cause: GapCause?
    /// The boundary of a boundary item.
    let boundary: TimelineBoundary?

    /// Decodes the shape query's columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.int64(0)
        role = try row.code(SequenceRole.self, 1)
        kind = try row.code(ItemKind.self, 2)
        eventID = try row.optionalText(3)
        gapID = try row.optionalInt64(4).map { raw throws(StoreFailure) in
            do {
                return try GapID(raw)
            } catch {
                throw row.failure(4, .outOfRange)
            }
        }
        backward = try row.optionalText(5)
        forward = try row.optionalText(6)
        cause = try row.optionalInt64(7).map { raw throws(StoreFailure) in
            guard let cause = GapCause(rawValue: raw) else {
                throw row.failure(7, .unknownCode(raw))
            }
            return cause
        }
        boundary = try row.optionalInt64(8).map { raw throws(StoreFailure) in
            guard let boundary = TimelineBoundary(rawValue: raw) else {
                throw row.failure(8, .unknownCode(raw))
            }
            return boundary
        }
    }

    /// The row as a shape item; event IDs are `$<tag>e<i>`.
    func item(tag: String) throws(StoreFailure) -> ShapeItem {
        switch (kind, eventID, cause, boundary) {
        case (.event, .some(let id), _, _):
            guard id.hasPrefix("$\(tag)e"), let index = Int(id.dropFirst(tag.count + 2)) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "foreign event \(id)"))
            }
            return .event(index)
        case (.gap, _, .some(let cause), _):
            return .gap(
                ShapeGap(
                    backward: backward.flatMap(ServerRoom.position(of:)), forward: forward.flatMap(ServerRoom.position(of:)), cause: cause))
        case (.boundary, _, _, .some(let boundary)):
            return .boundary(boundary)
        case (.event, _, _, _), (.gap, _, _, _), (.boundary, _, _, _):
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "incomplete timeline row"))
        }
    }
}

/// Every item of a room's sequences, main first, islands by rowid, items by key.
enum ShapeQuery: StoreQuery {
    /// The items.
    case items

    /// The room.
    typealias Bindings = RoomNid
    /// One item.
    typealias Row = ShapeRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ts.sequence_id, ts.role, ti.kind, er.event_id, ti.gap_id, g.backward_token, g.forward_token, g.cause, ti.boundary
        FROM timeline_sequence AS ts
        JOIN timeline_item AS ti ON ti.sequence_id = ts.sequence_id
        LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
        LEFT JOIN timeline_gap AS g ON g.gap_id = ti.gap_id
        WHERE ts.room_nid = ?1
        ORDER BY ts.role, ts.sequence_id, ti.order_key
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's `live_gap_seq`.
enum LiveGapSeqQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The value.
    typealias Row = Int64Row

    /// The SQL.
    var sql: StaticString { "SELECT live_gap_seq FROM room_meta WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A one-column integer row.
struct Int64Row: SQLRowDecodable, Sendable {
    /// The value.
    let value: Int64

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.int64(0)
    }
}
