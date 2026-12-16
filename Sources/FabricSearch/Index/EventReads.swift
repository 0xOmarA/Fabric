internal import FabricCore
package import FabricJSON
package import FabricStore

/// One stored event as the classifier reads it, with its effective content pointer.
/// FabricSearch queries the sync tables directly to keep the two modules independent (DC 1.3).
package struct StoredSearchEvent: SQLRowDecodable, Sendable {
    /// The room the event is stored in.
    package let room: RoomNid
    /// The sender used for message kinds in the search file.
    package let sender: UserNid
    /// The outer type (`m.room.encrypted` until EI decrypts).
    package let type: String
    /// Whether the envelope has a `state_key`.
    package let isState: Bool
    /// `origin_server_ts`, used only for the document key.
    package let originTimestamp: Int64
    /// How far it decoded.
    package let decode: DecodeOutcome
    /// Whether `raw` holds the redacted form.
    package let redaction: RedactionState
    /// Whether a timeline writer stored it.
    package let entry: TimelineEntry
    /// The exact stored bytes.
    package let raw: [UInt8]
    /// The effective content pointer, present once the relations index has seen the event.
    package let effective: EffectivePointer

    /// The outer content, including the relation on an encrypted event.
    package var cleartext: JSONView? { try? JSONDocument.parse(raw).root["content"] }

    /// Whether the relations index gave the event an edit, readable or not.
    package var edited: Bool {
        if case .present(_, .some) = effective { return true }
        return false
    }

    /// Decodes the joined row.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        type = try row.text(1)
        isState = try row.int64(2) != 0
        originTimestamp = try row.int64(3)
        decode = try row.code(DecodeOutcome.self, 4)
        redaction = try row.code(RedactionState.self, 5)
        entry = try row.code(TimelineEntry.self, 6)
        raw = try row.blob(7)
        switch try row.optionalBlob(8) {
        case .some(let version):
            let edit = try row.optionalInt64(9)
            do {
                effective = .present(version: version, edit: try edit.map { value throws(InternedIDError) in try EventNid(value) })
            } catch {
                throw row.failure(9, .outOfRange)
            }
        case .none:
            effective = .absent
        }
        do {
            sender = try UserNid(try row.int64(10))
        } catch {
            throw row.failure(10, .outOfRange)
        }
    }
}

/// `event_effective` as search needs it.
package enum EffectivePointer: Sendable, Equatable {
    /// The relations index wrote the pointer: the content version and the winning edit, if any.
    case present(version: [UInt8], edit: EventNid?)
    /// No pointer yet: the event has not entered the timeline, or the relations index has not run.
    case absent
}

/// Reads one event with its effective content pointer.
/// Once per dirty event.
package enum StoredSearchEventQuery: StoreQuery, SyncStatement, HotStatement {
    /// By event.
    case byNid

    /// The event.
    package typealias Bindings = EventNid
    /// The joined row.
    package typealias Row = StoredSearchEvent

    /// The SQL.
    package var sql: StaticString {
        """
        SELECT e.room_nid, e.type, e.state_key IS NOT NULL, e.origin_ts, e.decode, e.redaction, e.timeline_entry, e.raw,
               f.content_version, f.edit_nid, e.sender_nid
        FROM event AS e LEFT JOIN event_effective AS f ON f.event_nid = e.event_nid
        WHERE e.event_nid = ?
        """
    }
}

/// One stored edit's type and bytes.
struct StoredEditEvent: SQLRowDecodable, Sendable {
    /// The outer type.
    let type: String
    /// The stored bytes.
    let raw: [UInt8]

    /// Decodes `type, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        type = try row.text(0)
        raw = try row.blob(1)
    }
}

/// Reads the winning edit of an event.
/// Once per edited dirty event.
enum StoredEditQuery: StoreQuery, SyncStatement, HotStatement {
    /// By the edit's integer.
    case byNid

    /// The edit.
    typealias Bindings = EventNid
    /// Its type and bytes.
    typealias Row = StoredEditEvent

    /// The SQL.
    var sql: StaticString { "SELECT type, raw FROM event WHERE event_nid = ?" }
}

/// Reads only the content version of an event, for the fast path that skips unchanged documents.
/// Once per dirty event.
enum ContentVersionQuery: StoreQuery, SyncStatement, HotStatement {
    /// By event.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The version bytes.
    typealias Row = ContentVersionRow

    /// The SQL.
    var sql: StaticString { "SELECT content_version FROM event_effective WHERE event_nid = ?" }
}

/// One content version.
struct ContentVersionRow: SQLRowDecodable, Sendable {
    /// The bytes.
    let version: [UInt8]

    /// Decodes `content_version`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        version = try row.blob(0)
    }
}

/// The first item of a room's main sequence, which says how far stored history reaches (DC 14.4 "Coverage").
struct TopItemRow: SQLRowDecodable, Sendable {
    /// What occupies the slot.
    let kind: ItemKind
    /// The boundary, when the slot holds one.
    let boundary: TimelineBoundary?

    /// Decodes `kind, boundary`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(ItemKind.self, 0)
        switch try row.optionalInt64(1) {
        case .some(let code):
            guard let boundary = TimelineBoundary(rawValue: code) else {
                throw row.failure(1, .unknownCode(code))
            }
            self.boundary = boundary
        case .none:
            boundary = nil
        }
    }

    /// The reach this top item proves: a room-start or visibility boundary on top, else gaps remain.
    var reach: HistoryReach {
        switch (kind, boundary) {
        case (.boundary, .roomStart?): .reachesRoomStart
        case (.boundary, .visibilityLimit?): .reachesVisibilityLimit
        case (.boundary, .none), (.event, _), (.gap, _): .gapsRemain
        }
    }
}

/// Reads the top item of a room's main sequence.
/// Once per room a transaction touches.
enum TopItemQuery: StoreQuery, SyncStatement, HotStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The item.
    typealias Row = TopItemRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.kind, ti.boundary FROM timeline_sequence AS s
        JOIN timeline_item AS ti ON ti.sequence_id = s.sequence_id
        WHERE s.room_nid = ? AND s.role = 1 ORDER BY ti.order_key LIMIT 1
        """
    }
}
