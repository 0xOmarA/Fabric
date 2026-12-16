extension SyncTables {
    /// DC 3.4: receipts and the fully-read marker, account data, the rooms whose `m.marked_unread` flag an own
    /// receipt cleared only locally, ignored users, decoded `m.direct`, outgoing
    /// items and own receipts, the own typing states and presence choice to publish, shared-document echoes, bulk operations, fetch and lookup caches, the bootstrap
    /// plan, room health, and the compaction job's record and the rooms' last openings (DC 16).
    ///
    /// `account_data.room_nid`, `receipt.thread_root_nid` and `receipt_outbox.thread_root_nid` hold `-1` for
    /// rows outside a room or thread: SQLite treats `NULL`s in a key as distinct, so a nullable key column would
    /// admit duplicate rows. Each placeholder is pinned by `CHECK` to the enum column that decides it.
    static let localState: [StaticString] = [
        """
        CREATE TABLE receipt (
          room_nid        INTEGER NOT NULL,
          user_nid        INTEGER NOT NULL,
          receipt_type    INTEGER NOT NULL,       -- ReceiptType
          raw_type        TEXT    NOT NULL,
          thread          INTEGER NOT NULL,       -- ReceiptThread
          thread_root_nid INTEGER NOT NULL,       -- -1 unless thread = 3
          event_nid       INTEGER NOT NULL,
          receipt_ts      INTEGER,                -- present iff the receipt carried ts
          resolved_key    BLOB,                   -- present iff a named event is placed in main
          updated_commit  INTEGER NOT NULL,
          PRIMARY KEY (room_nid, user_nid, raw_type, thread, thread_root_nid),
          CHECK ((thread = 3) = (thread_root_nid <> -1))
        ) STRICT
        """,
        "CREATE INDEX receipt_event ON receipt (event_nid)",
        "CREATE INDEX receipt_thread_root ON receipt (thread_root_nid) WHERE thread = 3",
        """
        CREATE TABLE fully_read (
          room_nid     INTEGER PRIMARY KEY,
          event_nid    INTEGER NOT NULL,
          resolved_key BLOB                       -- present iff a named event is placed in main
        ) STRICT
        """,
        """
        CREATE TABLE account_data (
          scope       INTEGER NOT NULL,           -- AccountDataScope
          room_nid    INTEGER NOT NULL,           -- -1 for scope 1
          type        TEXT    NOT NULL,
          content     BLOB    NOT NULL,
          decode      INTEGER NOT NULL,           -- DecodeOutcome
          updated_commit INTEGER NOT NULL,
          PRIMARY KEY (scope, room_nid, type),
          CHECK ((scope = 1) = (room_nid = -1))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE TABLE marked_unread_clear (room_nid INTEGER PRIMARY KEY) STRICT",
        "CREATE TABLE ignored_user (user_nid INTEGER PRIMARY KEY, since_commit INTEGER NOT NULL) STRICT",
        """
        CREATE TABLE direct_entry (
          user_key   TEXT    NOT NULL,
          room_key   TEXT    NOT NULL,
          validity   INTEGER NOT NULL,            -- DirectEntryValidity
          PRIMARY KEY (user_key, room_key)
        ) STRICT, WITHOUT ROWID
        """,
        directHeld,
        carriedFrom,
        """
        CREATE TABLE outgoing (
          txn_id          TEXT    PRIMARY KEY,
          intent_id       BLOB    NOT NULL,
          room_nid        INTEGER NOT NULL,
          lane_seq        INTEGER NOT NULL,
          kind            INTEGER NOT NULL,       -- OutgoingKind
          target_kind     INTEGER NOT NULL,       -- RelationTarget
          target_event_nid INTEGER,               -- present iff target_kind = 2
          target_txn      TEXT,                   -- present iff target_kind = 3
          thread_root_nid INTEGER,                -- present iff sent into a thread
          content         BLOB    NOT NULL,
          phase           INTEGER NOT NULL,       -- OutgoingPhase (DC 12.3)
          progress        INTEGER,                -- present iff phase = uploading
          failure         TEXT,                   -- present iff phase in (waiting, uploading, blocked, failed): the phase detail as JSON (prerequisite, upload total, block or failure)
          event_nid       INTEGER,                -- present iff phase = sent
          created_commit  INTEGER NOT NULL,
          CHECK ((target_kind = 2) = (target_event_nid IS NOT NULL)),
          CHECK ((target_kind = 3) = (target_txn IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX outgoing_room ON outgoing (room_nid, lane_seq)",
        """
        CREATE TABLE receipt_outbox (
          room_nid        INTEGER NOT NULL,
          kind            INTEGER NOT NULL,       -- OwnMarkerKind
          thread          INTEGER NOT NULL,       -- ReceiptThread
          thread_root_nid INTEGER NOT NULL,       -- -1 unless thread = 3
          event_nid       INTEGER NOT NULL,
          desired_key     BLOB    NOT NULL,
          sent_key        BLOB,                   -- present iff a request for some position was acknowledged
          PRIMARY KEY (room_nid, kind, thread, thread_root_nid),
          CHECK ((thread = 3) = (thread_root_nid <> -1))
        ) STRICT
        """,
        "CREATE INDEX receipt_outbox_event ON receipt_outbox (event_nid)",
        "CREATE INDEX receipt_outbox_thread_root ON receipt_outbox (thread_root_nid) WHERE thread = 3",
        """
        CREATE TABLE typing_outbox (
          room_nid        INTEGER PRIMARY KEY,
          desired         INTEGER NOT NULL,       -- OwnTyping
          revision        INTEGER NOT NULL,       -- grows by one with every typing command of the room
          sent_revision   INTEGER,                -- present iff a request for some revision was acknowledged
          CHECK (revision > 0)
        ) STRICT
        """,
        """
        CREATE TABLE presence_outbox (
          id              INTEGER PRIMARY KEY CHECK (id = 1),
          desired         INTEGER NOT NULL,       -- OwnPresence
          revision        INTEGER NOT NULL,       -- grows by one with every presence command
          sent_revision   INTEGER,                -- present iff a request for some revision was acknowledged
          status          TEXT,                   -- the status_msg every publish sends (empty clears); absent until a choice sets or clears it
          CHECK (revision > 0)
        ) STRICT
        """,
        """
        CREATE TABLE shared_document_pending (
          intent_id   BLOB    PRIMARY KEY,
          doc_key     TEXT    NOT NULL,
          patch       BLOB    NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX shared_document_pending_key ON shared_document_pending (doc_key)",
        """
        CREATE TABLE bulk_operation (
          op_id       BLOB    NOT NULL,
          intent_id   BLOB    NOT NULL,
          room_nid    INTEGER NOT NULL,
          PRIMARY KEY (op_id, intent_id)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE event_fetch (
          room_nid    INTEGER NOT NULL,
          event_id    TEXT    NOT NULL,
          outcome     INTEGER NOT NULL,           -- FetchOutcome
          attempts    INTEGER NOT NULL,
          recorded_commit INTEGER NOT NULL,       -- commit of the last outcome write (DC 16 prunes old negatives)
          PRIMARY KEY (room_nid, event_id)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE sender_lookup (
          room_nid    INTEGER NOT NULL,
          user_nid    INTEGER NOT NULL,
          outcome     INTEGER NOT NULL,           -- SenderLookupOutcome
          attempts    INTEGER NOT NULL,
          queued_commit INTEGER NOT NULL,
          PRIMARY KEY (room_nid, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE space_hierarchy_cache (
          space_room_id   TEXT    NOT NULL,
          page            INTEGER NOT NULL,
          body            BLOB    NOT NULL,
          fetched_commit  INTEGER NOT NULL,
          PRIMARY KEY (space_room_id, page)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE bootstrap_plan (
          room_nid   INTEGER PRIMARY KEY,
          priority   INTEGER NOT NULL,
          state      INTEGER NOT NULL,            -- BootstrapChunkState
          attempts   INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE room_health (
          room_nid        INTEGER PRIMARY KEY,
          state           INTEGER NOT NULL,       -- RoomHealthState
          reason          INTEGER NOT NULL,       -- RoomAnomaly code (DC 6.9)
          detected_commit INTEGER NOT NULL,
          repairs         INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE compaction_state (
          id                 INTEGER PRIMARY KEY CHECK (id = 1),
          last_run_commit    INTEGER NOT NULL,       -- commit at which the last compaction run finished
          over_budget_bytes  INTEGER,                -- present iff that run ended over budget (DC 16)
          over_budget_commit INTEGER,                -- present iff over_budget_bytes
          checkpoint         INTEGER NOT NULL,       -- CheckpointStanding
          budget_bytes       INTEGER NOT NULL,
          encrypted_history  INTEGER NOT NULL,       -- EncryptedHistoryRetention
          CHECK ((over_budget_bytes IS NULL) = (over_budget_commit IS NULL)),
          CHECK (budget_bytes > 0)
        ) STRICT
        """,
        """
        CREATE TABLE room_opened (
          room_nid   INTEGER PRIMARY KEY,
          opened_ms  INTEGER NOT NULL               -- homeserver time of the newest opening (DC 16)
        ) STRICT
        """,
    ]

    /// Direct invitations accepted by a guest who cannot yet write `m.direct`.
    static let directHeld: StaticString = """
        CREATE TABLE direct_held (
          room_nid      INTEGER PRIMARY KEY,
          inviter_nid   INTEGER NOT NULL,
          held_commit   INTEGER NOT NULL
        ) STRICT
        """

    /// Guest accounts whose state was already carried over.
    static let carriedFrom: StaticString = """
        CREATE TABLE carried_from (
          account_key   TEXT    PRIMARY KEY,
          carried_commit INTEGER NOT NULL
        ) STRICT
        """
}
