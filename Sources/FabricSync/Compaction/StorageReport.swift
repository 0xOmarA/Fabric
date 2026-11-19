package import FabricStore

/// The account store's storage use per class, for settings (DC 16 "Storage use per class is shown in settings"), with
/// the budget, its standing, and the encrypted share of event bytes that the "Keep all encrypted history" setting is
/// shown with.
///
/// Measured on a reader snapshot from SQLite's `dbstat` table (every b-tree's pages), so it costs a walk of the file:
/// settings ask when they are shown, never a hot path. Every table maps to one class; a table this build does not
/// know counts as `other`, which a test keeps empty for the tables of this build.
///
/// ```swift
/// let report = try await readers.read { snapshot throws(StoreFailure) in try StorageReport.measure(in: snapshot) }.value
/// ```
package struct StorageReport: Sendable, Equatable {
    /// The file and its free pages.
    package let space: StoreSpace
    /// Bytes per class, every class present (zero when empty), in `StorageClass` order.
    package let classes: [StorageClassUse]
    /// Raw bytes of stored events of encrypted rooms.
    package let encryptedEventBytes: StoreBytes
    /// Raw bytes of all stored events.
    package let eventBytes: StoreBytes
    /// The compaction record: settings and how the last run ended against the budget.
    package let record: CompactionRecord

    /// The report of a snapshot.
    package static func measure(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StorageReport {
        var bytes: [StorageClass: Int64] = [:]
        for row in try snapshot.query(StorageUseQuery.perTable, NoBindings()) {
            let storageClass = StorageClass(table: row.table)
            bytes[storageClass, default: 0] &+= row.bytes
        }
        let events = try snapshot.query(EventBytesQuery.split, RoomEncryptionState.encrypted).first ?? EventBytes(total: 0, encrypted: 0)
        return StorageReport(
            space: try StoreSpace.measure(in: snapshot),
            classes: StorageClass.allCases.map { StorageClassUse(storageClass: $0, bytes: StoreBytes(clamping: bytes[$0] ?? 0)) },
            encryptedEventBytes: StoreBytes(clamping: events.encrypted), eventBytes: StoreBytes(clamping: events.total),
            record: try CompactionRecord.read(in: snapshot))
    }

    /// The bytes of one class.
    package func bytes(of storageClass: StorageClass) -> StoreBytes {
        classes.first { $0.storageClass == storageClass }?.bytes ?? StoreBytes(clamping: 0)
    }
}

/// One class's bytes.
package struct StorageClassUse: Sendable, Equatable {
    /// The class.
    package let storageClass: StorageClass
    /// Its bytes (tables and their indexes).
    package let bytes: StoreBytes
}

/// The storage classes of DC 16's table, as settings show them.
package enum StorageClass: Sendable, Hashable, CaseIterable {
    /// Events, timelines, relations, threads and decrypted payloads: the evictable history.
    case history
    /// The message index and the directories.
    case search
    /// Room state, members, receipts, account data, summaries, spaces: permanent, bounded by rooms and members.
    case rooms
    /// Keys, sessions, devices, trust and the replay guard.
    case crypto
    /// The notification ledger.
    case notifications
    /// Interned identifiers.
    case interning
    /// Intents, commands and job marks.
    case work
    /// Fetch, lookup and hierarchy caches, the homeserver's facts, bootstrap and compaction bookkeeping, schema and
    /// store metadata.
    case bookkeeping
    /// A table this build does not classify.
    case other

    /// The class of a table (an index counts with its table; FTS5 shadow tables with their table).
    init(table: String) {
        if let known = Self.tables[table] {
            self = known
        } else if table.hasPrefix("search_fts") || table.hasPrefix("room_directory_") || table.hasPrefix("people_") {
            self = .search
        } else if table.hasPrefix("notify_") {
            self = .notifications
        } else if table.hasPrefix("sqlite_") {
            self = .bookkeeping
        } else {
            self = .other
        }
    }

    /// The tables of this build by class.
    private static let tables: [String: StorageClass] = [
        "event": .history,
        "event_txn": .history,
        "timeline_sequence": .history,
        "timeline_item": .history,
        "timeline_gap": .history,
        "timeline_page_boundary": .history,
        "thread_item": .history,
        "thread_gap": .history,
        "thread_state": .history,
        "event_relation": .history,
        "redacted_relation": .history,
        "event_thread": .history,
        "event_effective": .history,
        "reaction_aggregate": .history,
        "thread_summary": .history,
        "decrypted_event": .history,
        "undecryptable": .history,
        "redecrypt_mark": .history,
        "call": .history,
        "call_event": .history,
        "search_doc": .search,
        "search_pending": .search,
        "search_coverage": .search,
        "search_outbox": .search,
        "search_state": .search,
        "search_kept": .search,
        "sync_position": .rooms,
        "room_meta": .rooms,
        "held_room": .rooms,
        "refused_knock": .rooms,
        "room_parts_coverage": .rooms,
        "accepted_invite_token": .rooms,
        "room_state": .rooms,
        "room_member": .rooms,
        "room_member_count": .rooms,
        "member_profile_seen": .rooms,
        "room_encryption": .rooms,
        "room_invite": .rooms,
        "invite_dismissal": .rooms,
        "server_hint": .rooms,
        "receipt": .rooms,
        "fully_read": .rooms,
        "account_data": .rooms,
        "own_emoji_use": .rooms,
        "marked_unread_clear": .rooms,
        "ignored_user": .rooms,
        "unignored_user": .rooms,
        "room_expected_encryption": .rooms,
        "room_creation_invitee": .rooms,
        "direct_entry": .rooms,
        "direct_held": .rooms,
        "carried_from": .bookkeeping,
        "access_arrival": .bookkeeping,
        "access_arrival_epoch": .bookkeeping,
        "room_summary": .rooms,
        "member_display": .rooms,
        "room_unread": .rooms,
        "room_list_entry": .rooms,
        "room_user_tag": .rooms,
        "room_list_rekey": .bookkeeping,
        "member_name_refold": .bookkeeping,
        "space_edge": .rooms,
        "space_closure": .rooms,
        "room_opened": .rooms,
        "outgoing": .rooms,
        "receipt_outbox": .rooms,
        "typing_outbox": .rooms,
        "presence_outbox": .rooms,
        "shared_document_pending": .rooms,
        "bulk_operation": .rooms,
        "olm_account": .crypto,
        "outbound_megolm": .crypto,
        "key_share": .crypto,
        "deferred_recipient": .crypto,
        "inbound_megolm": .crypto,
        "megolm_index_use": .crypto,
        "withheld_notice": .crypto,
        "device": .crypto,
        "tracked_user": .crypto,
        "cross_signing_key": .crypto,
        "identity_pin": .crypto,
        "held_signature_refusal": .crypto,
        "sharing_policy_account": .crypto,
        "sharing_policy_room": .crypto,
        "olm_session": .crypto,
        "olm_seen": .crypto,
        "olm_repair": .crypto,
        "prekey": .crypto,
        "otk_report": .crypto,
        "key_request": .crypto,
        "incoming_request": .crypto,
        "secret_request": .crypto,
        "verification_flow": .crypto,
        "private_key": .crypto,
        "backup_state": .crypto,
        "restore_progress": .crypto,
        "backup_held_copy": .crypto,
        "backup_fetch_asked": .crypto,
        "backup_keys_mark": .crypto,
        "withheld_share": .crypto,
        "retired_outbound": .crypto,
        "share_catch_up": .crypto,
        "wrong_listing": .crypto,
        "import_held_copy": .crypto,
        "pending_bundle": .crypto,
        "identity_binding": .crypto,
        "identity_operation": .crypto,
        "device_bootstrap": .crypto,
        "credentials": .crypto,
        "guest_upgrade": .bookkeeping,
        "account": .crypto,
        "pending_server_logout": .crypto,
        "identity_session": .crypto,
        "room_ref": .interning,
        "user_ref": .interning,
        "event_ref": .interning,
        "intent": .work,
        "intent_dependency": .work,
        "intent_watch": .work,
        "intent_transmission": .work,
        "intent_bound": .work,
        "job_mark": .work,
        "withdrawn_command": .work,
        "agent_command": .work,
        "imported_command": .work,
        "command": .work,
        "event_fetch": .bookkeeping,
        "sender_lookup": .bookkeeping,
        "space_hierarchy_cache": .bookkeeping,
        "bootstrap_plan": .bookkeeping,
        "room_health": .bookkeeping,
        "quarantine": .bookkeeping,
        "quarantine_item": .bookkeeping,
        "health_notice": .bookkeeping,
        "store_meta": .bookkeeping,
        "store_identity": .bookkeeping,
        "schema_module": .bookkeeping,
        "migration_job": .bookkeeping,
        "retired_salvage": .bookkeeping,
        "compaction_state": .bookkeeping,
        "ownership": .bookkeeping,
        "server_facts": .bookkeeping,
    ]
}

/// One table's bytes from `dbstat`.
struct TableBytes: Sendable, SQLRowDecodable {
    /// The table (an index's table).
    let table: String
    /// Its pages' bytes.
    let bytes: Int64

    /// Decodes `tbl_name, bytes`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        table = try row.text(0)
        bytes = try row.int64(1)
    }
}

/// Bytes per table, indexes counted with their table.
enum StorageUseQuery: StoreQuery {
    /// Every b-tree.
    case perTable

    /// No parameters.
    typealias Bindings = NoBindings
    /// One table.
    typealias Row = TableBytes

    /// The SQL.
    var sql: StaticString {
        """
        SELECT coalesce(s.tbl_name, d.name), sum(d.pgsize) FROM dbstat AS d
        LEFT JOIN sqlite_schema AS s ON s.name = d.name
        GROUP BY coalesce(s.tbl_name, d.name)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The raw bytes of stored events, all and of encrypted rooms.
struct EventBytes: Sendable, SQLRowDecodable {
    /// All events.
    let total: Int64
    /// Events of encrypted rooms.
    let encrypted: Int64

    /// Bytes from their parts.
    init(total: Int64, encrypted: Int64) {
        self.total = total
        self.encrypted = encrypted
    }

    /// Decodes `total, encrypted`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        total = try row.int64(0)
        encrypted = try row.int64(1)
    }
}

/// Sums `event.raw_size`.
enum EventBytesQuery: StoreQuery {
    /// All and encrypted.
    case split

    /// The encrypted state's code.
    typealias Bindings = RoomEncryptionState
    /// The sums.
    typealias Row = EventBytes

    /// The SQL.
    var sql: StaticString {
        """
        SELECT coalesce(sum(e.raw_size), 0), coalesce(sum(CASE WHEN r.state = ?1 THEN e.raw_size ELSE 0 END), 0)
        FROM event AS e LEFT JOIN room_encryption AS r ON r.room_nid = e.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
