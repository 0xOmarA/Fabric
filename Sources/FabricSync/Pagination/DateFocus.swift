package import FabricCore
package import FabricStore

/// Where a jump to date lands (DC 9.9 "Jump to date"): the nearest message to centre on, its `origin_server_ts`, and
/// whether that lies within a day of the instant asked for.
///
/// `/timestamp_to_event` may name an event the timeline does not draw (a state event, a reaction, an edit, a thread
/// reply; `room_event_by_timestamp.yaml`), so the jump centres the nearest message in the asked direction instead: an
/// event without a `state_key` that renders as its own row of `main` (`PageVisibility`, and not in a thread). State
/// changes are never the centre; a window around the message shows them next to it.
///
/// ```swift
/// if case .focusedDate(.centred(let focus)) = await controller.paginate(.focusDate(room, instant, .forward)) {
///     window.center(on: focus.placement.event)
/// }
/// ```
package struct DateFocus: Sendable, Equatable {
    /// How far from the instant asked for a message may lie before the jump says it is outside the range.
    package static let rangeBound: Duration = .seconds(86_400)

    /// The message and where it is placed.
    package let placement: FocusPlacement
    /// Its `origin_server_ts`.
    package let timestamp: ServerInstant
    /// Whether it lies within `rangeBound` of the instant asked for.
    package let range: DateFocusRange

    /// The landing at `placement`, sent at `timestamp`, for a jump to `instant`.
    package init(placement: FocusPlacement, timestamp: ServerInstant, asked instant: ServerInstant) {
        self.placement = placement
        self.timestamp = timestamp
        let distance = timestamp > instant ? instant.duration(to: timestamp) : timestamp.duration(to: instant)
        range = distance > Self.rangeBound ? .outsideRange(closest: timestamp) : .withinRange
    }
}

/// Whether the message a jump landed on is near the instant asked for.
package enum DateFocusRange: Sendable, Equatable {
    /// Within `DateFocus.rangeBound`.
    case withinRange
    /// Further away: the closest message found in that direction was sent at this instant, which the surface says.
    case outsideRange(closest: ServerInstant)
}

/// What a jump to date found (DC 9.9).
package enum DateFocusResult: Sendable, Equatable {
    /// The nearest message in the direction, placed.
    case centred(DateFocus)
    /// No event lies on that side of the instant (`M_NOT_FOUND`), or none of the events there is a message.
    case noEventInDirection
    /// The server's event is placed here, but no message was found next to it within the demand's request budget (or
    /// the history there is unavailable); the view centres the server's event.
    case nothingShownNearby(FocusPlacement)
    /// `/context` did not find the event the server named.
    case notFound
    /// The server refused the room's history.
    case forbidden
    /// A request failed; the view may ask again.
    case unavailable(FailureClass)
    /// The store could not be read or written.
    case storeFailed(StoreFailure)
}

/// One step of the search for the nearest message (DC 9.9): read in one snapshot from the server's event in the asked
/// direction, through its sequence's stored rows.
enum DateScanStep: Sendable, Equatable {
    /// The nearest message, sent at this instant.
    case found(FocusPlacement, ServerInstant)
    /// The rows reach this gap first: a page into it may bring the message.
    case gap(GapID)
    /// The sequence ends (its start or its live end) with no message.
    case end
    /// The server's event is no longer placed.
    case notPlaced
}

/// Reads the rows of a sequence from an event in one direction until a message, a gap or the sequence's end.
enum DateScan {
    /// How many rows one read takes.
    private static let readSize: Int64 = 64

    /// The step from `event` in `direction` in `room`, read in `snapshot`.
    static func step(from event: EventId, direction: PaginationDirection, in room: RoomId, _ snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> DateScanStep
    {
        guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event),
            reference.container == roomNid, let start = try snapshot.query(ItemPositionQuery.ofEvent, reference.nid.value).first
        else {
            return .notPlaced
        }
        let query: DateScanQuery = direction == .forward ? .forward : .backward
        var key = start.order
        var skipKey = false
        while true {
            let rows = try snapshot.query(query, Parameters(start.sequence, key, readSize))
            let fresh = skipKey ? rows.filter { $0.order != key } : rows
            for row in fresh {
                switch row.content {
                case .message(let id, let timestamp):
                    return .found(FocusPlacement(event: id, sequence: start.sequence, role: start.role), timestamp)
                case .gap(let gap):
                    return .gap(gap)
                case .boundary:
                    return .end
                case .notShown:
                    continue
                }
            }
            guard Int64(rows.count) == readSize, let last = rows.last else {
                return .end
            }
            key = last.order
            skipKey = true
        }
    }
}

/// One row as the search reads it.
private struct DateScanRow: Sendable, SQLRowDecodable {
    /// Its key.
    let order: OrderKey
    /// What it holds, as the search sees it.
    let content: DateScanContent

    /// Decodes `order_key, kind, gap_id, event_id, type, has_state_key, origin_ts, rel_type, in_thread`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        order = try row.orderKey(0)
        switch try row.code(ItemKind.self, 1) {
        case .gap:
            content = .gap(try row.gapID(2))
        case .boundary:
            content = .boundary
        case .event:
            let type = try row.text(4)
            let relation = try row.optionalInt64(7)
            let stateKeyed = try row.int64(5)
            let inThread = try row.int64(8)
            let shown = stateKeyed == 0 && inThread == 0 && !PageVisibility.hiddenTypes.contains(type) && !Self.foldedRelations.contains(relation ?? 0)
            guard shown else {
                content = .notShown
                return
            }
            do {
                content = .message(try EventId(try row.text(3)), ServerInstant(milliseconds: try row.int64(6)))
            } catch {
                throw row.failure(3, .outOfRange)
            }
        }
    }

    /// The relation types whose events change another row instead of showing one (`RelationType` codes of
    /// `m.replace`, `m.annotation` and `m.thread`); a removed reaction, edit or reference reads as an annotation
    /// (`RelationRowValue.removed`), so a date never lands on it.
    private static let foldedRelations: Set<Int64> = [
        FabricStore.RelationType.replace.rawValue, FabricStore.RelationType.annotation.rawValue, FabricStore.RelationType.thread.rawValue,
    ]
}

/// What a row holds, as the search sees it.
private enum DateScanContent: Sendable {
    /// A message, sent at this instant.
    case message(EventId, ServerInstant)
    /// An event the timeline does not centre on.
    case notShown
    /// A gap.
    case gap(GapID)
    /// A boundary.
    case boundary
}

/// The rows of a sequence from a key, with what decides whether each is a message, leaving out ignored senders as
/// every window does (DC 9.9).
private enum DateScanQuery: StoreQuery {
    /// From the key on, oldest first.
    case forward
    /// From the key back, newest first.
    case backward

    /// Sequence, key (included), limit.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64>
    /// One row.
    typealias Row = DateScanRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .forward:
            """
            SELECT ti.order_key, ti.kind, ti.gap_id, er.event_id, e.type, e.state_key IS NOT NULL, e.origin_ts,
                   CASE WHEN rel.validity = 3 AND rel.raw_rel_type IN ('m.annotation', 'm.replace', 'm.reference') THEN 2 ELSE rel.rel_type END,
                   COALESCE(et.thread = 2, 0)
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN event_relation AS rel ON rel.relating_nid = ti.event_nid
            LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
            WHERE ti.sequence_id = ?1 AND ti.order_key >= ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key ASC LIMIT ?3
            """
        case .backward:
            """
            SELECT ti.order_key, ti.kind, ti.gap_id, er.event_id, e.type, e.state_key IS NOT NULL, e.origin_ts,
                   CASE WHEN rel.validity = 3 AND rel.raw_rel_type IN ('m.annotation', 'm.replace', 'm.reference') THEN 2 ELSE rel.rel_type END,
                   COALESCE(et.thread = 2, 0)
            FROM timeline_item AS ti
            LEFT JOIN event AS e ON e.event_nid = ti.event_nid
            LEFT JOIN event_ref AS er ON er.event_nid = ti.event_nid
            LEFT JOIN event_relation AS rel ON rel.relating_nid = ti.event_nid
            LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
            WHERE ti.sequence_id = ?1 AND ti.order_key <= ?2
              AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = e.sender_nid)
            ORDER BY ti.order_key DESC LIMIT ?3
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per jump to date.
    var heat: StatementHeat { .ordinary }
}
