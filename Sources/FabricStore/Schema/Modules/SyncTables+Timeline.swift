extension SyncTables {
    /// DC 3.3: every known event, own transaction IDs, timeline sequences with their items and gaps, page
    /// boundaries for eviction, and per-thread order.
    ///
    /// `event` holds every event Fabric knows; `timeline_entry` says whether a timeline writer has stored it or
    /// only a state block carried it (the relations index's inputs, DC 8.1); `timeline_item` holds only events
    /// placed in a room order, so an event without an item is known but unplaced and never renders inside a
    /// timeline. The partial unique index `timeline_item_event` gives every event at most one slot in any sequence
    /// (C45).
    static let eventsAndTimeline: [StaticString] = [
        """
        CREATE TABLE event (
          event_nid      INTEGER PRIMARY KEY,
          room_nid       INTEGER NOT NULL,
          sender_nid     INTEGER NOT NULL,
          type           TEXT    NOT NULL,
          state_key      TEXT,                    -- present iff the envelope has state_key
          origin_ts      INTEGER NOT NULL,
          decode         INTEGER NOT NULL,        -- DecodeOutcome
          redaction      INTEGER NOT NULL,        -- RedactionState
          redacted_by    INTEGER,                 -- present iff redacted
          raw            BLOB    NOT NULL,
          raw_size       INTEGER NOT NULL,
          first_arrival  INTEGER NOT NULL,
          first_commit   INTEGER NOT NULL,
          timeline_entry INTEGER NOT NULL,        -- TimelineEntry
          CHECK ((redaction = 2) = (redacted_by IS NOT NULL)),
          CHECK (raw_size <= 1048576)
        ) STRICT
        """,
        "CREATE INDEX event_room_type ON event (room_nid, type)",
        eventMemberKey,
        roomSender,
        """
        CREATE TABLE event_txn (
          txn_id     TEXT    PRIMARY KEY,
          event_nid  INTEGER NOT NULL UNIQUE,
          intent_id  BLOB                         -- present iff the intent still exists
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE timeline_sequence (
          sequence_id       INTEGER PRIMARY KEY,
          room_nid          INTEGER NOT NULL,
          role              INTEGER NOT NULL,     -- SequenceRole
          membership_epoch  INTEGER NOT NULL,
          created_commit    INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE UNIQUE INDEX timeline_sequence_main ON timeline_sequence (room_nid) WHERE role = 1",
        """
        CREATE TABLE timeline_item (
          sequence_id     INTEGER NOT NULL,
          order_key       BLOB    NOT NULL,
          kind            INTEGER NOT NULL,       -- ItemKind
          event_nid       INTEGER,                -- present iff kind = 1
          gap_id          INTEGER,                -- present iff kind = 2
          boundary        INTEGER,                -- TimelineBoundary; present iff kind = 3
          inserted_commit INTEGER NOT NULL,
          PRIMARY KEY (sequence_id, order_key),
          CHECK ((kind = 1) = (event_nid IS NOT NULL)),
          CHECK ((kind = 2) = (gap_id IS NOT NULL)),
          CHECK ((kind = 3) = (boundary IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE UNIQUE INDEX timeline_item_event ON timeline_item (event_nid) WHERE event_nid IS NOT NULL",
        "CREATE UNIQUE INDEX timeline_item_gap ON timeline_item (gap_id) WHERE gap_id IS NOT NULL",
        """
        CREATE TABLE timeline_gap (
          gap_id          INTEGER PRIMARY KEY,
          sequence_id     INTEGER NOT NULL,
          backward_token  TEXT,                   -- present iff known
          forward_token   TEXT,                   -- present iff known
          cause           INTEGER NOT NULL,       -- GapCause
          fill            INTEGER NOT NULL,       -- GapFill
          attempts        INTEGER NOT NULL,
          last_failure    TEXT,                   -- present iff a fill failed
          created_commit  INTEGER NOT NULL,
          CHECK (backward_token IS NOT NULL OR forward_token IS NOT NULL),
          CHECK ((fill = 2) = (last_failure IS NOT NULL))
        ) STRICT
        """,
        gapSequence,
        """
        CREATE TABLE timeline_page_boundary (
          sequence_id  INTEGER NOT NULL,
          order_key    BLOB    NOT NULL,
          token        TEXT    NOT NULL,
          PRIMARY KEY (sequence_id, order_key)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE thread_item (
          root_nid        INTEGER NOT NULL,
          order_key       BLOB    NOT NULL,
          kind            INTEGER NOT NULL,       -- ItemKind (event or gap)
          event_nid       INTEGER,                -- present iff kind = 1
          gap_id          INTEGER,                -- present iff kind = 2
          PRIMARY KEY (root_nid, order_key),
          CHECK ((kind = 1) = (event_nid IS NOT NULL)),
          CHECK ((kind = 2) = (gap_id IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE UNIQUE INDEX thread_item_event ON thread_item (event_nid) WHERE event_nid IS NOT NULL",
        """
        CREATE TABLE thread_gap (
          gap_id      INTEGER PRIMARY KEY,
          root_nid    INTEGER NOT NULL,
          from_token  TEXT    NOT NULL,
          to_token    TEXT,                       -- present iff the older side is bounded by a known position
          fill        INTEGER NOT NULL,           -- GapFill
          attempts    INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE thread_state (
          root_nid            INTEGER PRIMARY KEY,
          room_nid            INTEGER NOT NULL,
          continuous_through  TEXT    NOT NULL,
          room_gap_seq        INTEGER NOT NULL
        ) STRICT
        """,
    ]

    /// Locates the account’s own join events.
    static let eventMemberKey: StaticString = "CREATE INDEX event_member_key ON event (room_nid, state_key) WHERE type = 'm.room.member'"

    /// Finds a sender’s newest event in the room.
    static let roomSender: StaticString = "CREATE INDEX event_room_sender ON event (room_nid, sender_nid)"

    /// Counts gaps in one sequence.
    static let gapSequence: StaticString = "CREATE INDEX timeline_gap_sequence ON timeline_gap (sequence_id)"
}
