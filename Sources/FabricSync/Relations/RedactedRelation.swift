internal import FabricCore
internal import FabricStore

/// Records what a redacted event's relation was (`redacted_relation`, DC 8.2, owner report R19): the `rel_type` as sent of
/// an `m.annotation`, `m.replace` or `m.reference`, written by `RedactionCascade` in the transaction that applies the
/// redaction, while the stored bytes still carry `m.relates_to`.
enum RedactedRelationWrite: StoreStatement {
    /// Records the type; a second redaction of the same event changes nothing.
    case record

    /// The redacted event, its `rel_type` as sent.
    typealias Bindings = Parameters<EventNid, String>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO redacted_relation (event_nid, raw_rel_type) VALUES (?1, ?2) ON CONFLICT (event_nid) DO NOTHING"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// What a redacted event's relation was, if it was one (hot: per redacted event whose bytes carry no relation, in every
/// relation row computed; a primary-key probe).
enum RedactedRelationQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// `raw_rel_type`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT raw_rel_type FROM redacted_relation WHERE event_nid = ?" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per redacted event a relation row is computed for.
    var heat: StatementHeat { .hot }
}
