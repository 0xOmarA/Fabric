internal import FabricStore

/// Redaction evidence for a relation.
enum RedactedRelationSQL {
    /// Records what a redacted event's relation was (`redacted_relation`, DC 8.2, owner report R19): the `rel_type` as sent of
    /// an `m.annotation`, `m.replace` or `m.reference`, written by `RedactionCascade` in the transaction that applies the
    /// redaction, while the stored bytes still carry `m.relates_to`.
    /// Records the type; a second redaction of the same event changes nothing.
    /// Binds the redacted event, its `rel_type` as sent.
    static let record: some StoreStatement<Parameters<EventNid, String>> = SyncModule.statement(
        "INSERT INTO redacted_relation (event_nid, raw_rel_type) VALUES (?1, ?2) ON CONFLICT (event_nid) DO NOTHING"
    )

    /// What a redacted event's relation was, if it was one (hot: per redacted event whose bytes carry no relation, in every
    /// relation row computed; a primary-key probe).
    /// Runs per redacted event a relation row is computed for.
    /// Binds the event.
    /// `raw_rel_type`.
    static let byEvent: some HotQuery<EventNid, String> = SyncModule.hotQuery(
        "SELECT raw_rel_type FROM redacted_relation WHERE event_nid = ?"
    )
}
