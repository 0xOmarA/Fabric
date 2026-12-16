extension SyncTables {
    /// DC 3.5: the outputs of DC's projections (relations, summaries, unread counts, room-list order and the
    /// space graph), written only by their projection (backbone 2.3).
    ///
    /// `event_relation_room` and `reaction_aggregate_room` (whose `room_nid` is the target's home: the room it is
    /// stored in, else the room it was first named from) let a room's repair and audit read the room's relation
    /// rows and aggregates without reading the account's (DC 6.9, Law 11).
    ///
    /// `room_user_tag` is the room-list order's index of user tags (DC 10.5): one row per listed room and user tag,
    /// keyed by the tag's `order`, the room's activity and the room, so the account's tags and the rooms under one tag
    /// are indexed reads. `room_list_rekey` names the rooms whose entries a migration asked the list order to write
    /// again (`RoomListRekeyJob`, sync version 3's new sort-key layout).
    ///
    /// `room_unread.root_nid` holds `-1` for the room-total and main scopes, pinned by `CHECK` to `thread`, for
    /// the same reason as the placeholders of DC 3.4.
    static let projections: [StaticString] = [
        """
        CREATE TABLE event_relation (
          relating_nid   INTEGER PRIMARY KEY,
          room_nid       INTEGER NOT NULL,
          target_nid     INTEGER NOT NULL,
          rel_type       INTEGER NOT NULL,        -- RelationType
          raw_rel_type   TEXT    NOT NULL,
          sender_nid     INTEGER NOT NULL,
          key            TEXT,                    -- present iff annotation
          key_norm       TEXT,                    -- present iff annotation
          validity       INTEGER NOT NULL,        -- RelationValidity
          validity_reason INTEGER,                -- present iff validity = 2
          order_ts       INTEGER NOT NULL,
          CHECK ((rel_type = 2) = (key IS NOT NULL)),
          CHECK ((validity = 2) = (validity_reason IS NOT NULL))
        ) STRICT
        """,
        "CREATE INDEX event_relation_target ON event_relation (target_nid, rel_type, validity)",
        "CREATE INDEX event_relation_room ON event_relation (room_nid, rel_type, validity, target_nid)",
        """
        CREATE TABLE event_thread (
          event_nid  INTEGER PRIMARY KEY,
          thread     INTEGER NOT NULL,            -- ThreadAssignment
          root_nid   INTEGER,                     -- present iff thread = 2
          waits_on   INTEGER,                     -- present iff thread = 3
          CHECK ((thread = 2) = (root_nid IS NOT NULL)),
          CHECK ((thread = 3) = (waits_on IS NOT NULL))
        ) STRICT
        """,
        "CREATE INDEX event_thread_root ON event_thread (root_nid) WHERE root_nid IS NOT NULL",
        "CREATE INDEX event_thread_waits ON event_thread (waits_on) WHERE waits_on IS NOT NULL",
        """
        CREATE TABLE event_effective (
          event_nid       INTEGER PRIMARY KEY,
          edit_nid        INTEGER,                -- present iff edited
          pending_edit_txn TEXT,                  -- present iff a queued own edit exists
          edit_count      INTEGER NOT NULL,
          content_version BLOB    NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE reaction_aggregate (
          target_nid  INTEGER NOT NULL,
          key_norm    TEXT    NOT NULL,
          room_nid    INTEGER NOT NULL,           -- the target's home when the row was written
          count       INTEGER NOT NULL,
          own_relating_nid INTEGER,               -- present iff the user's confirmed reaction exists
          own_txn     TEXT,                       -- present iff the user's reaction is still outgoing
          first_order INTEGER NOT NULL,
          PRIMARY KEY (target_nid, key_norm)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX reaction_aggregate_room ON reaction_aggregate (room_nid, target_nid)",
        """
        CREATE TABLE thread_summary (
          root_nid          INTEGER PRIMARY KEY,
          room_nid          INTEGER NOT NULL,
          reply_count       INTEGER NOT NULL,
          server_count      INTEGER,              -- present iff a bundle reported m.thread.count
          latest_nid        INTEGER NOT NULL,
          participated      INTEGER NOT NULL,     -- Participation
          activity_commit   INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX thread_summary_room ON thread_summary (room_nid, activity_commit)",
        "CREATE INDEX thread_summary_latest ON thread_summary (latest_nid)",
        """
        CREATE TABLE room_summary (
          room_nid          INTEGER PRIMARY KEY,
          display_name      BLOB    NOT NULL,
          name_source       INTEGER NOT NULL,     -- NameSource
          avatar_mxc        TEXT,                 -- present iff a valid avatar is derivable
          kind              INTEGER NOT NULL,     -- RoomKind
          directness        INTEGER NOT NULL,     -- Directness
          encryption        INTEGER NOT NULL,     -- EncryptionDisplay
          latest_kind       INTEGER NOT NULL,     -- LatestKind
          latest_event_nid  INTEGER,              -- present iff latest_kind = 2
          latest_txn        TEXT,                 -- present iff latest_kind = 3
          preview_text      BLOB,                 -- present iff a preview exists
          preview_state     INTEGER NOT NULL,     -- PreviewState
          bump_commit       INTEGER NOT NULL,
          bump_ts           INTEGER NOT NULL,
          send_queue        INTEGER NOT NULL,     -- SendQueueState
          tags              BLOB    NOT NULL,
          predecessor_nid   INTEGER,              -- present iff m.room.create names a predecessor
          successor_nid     INTEGER,              -- present iff a valid m.room.tombstone exists
          health            INTEGER NOT NULL,     -- SummaryHealth
          CHECK ((latest_kind = 2) = (latest_event_nid IS NOT NULL)),
          CHECK ((latest_kind = 3) = (latest_txn IS NOT NULL))
        ) STRICT
        """,
        successorIndex,
        """
        CREATE TABLE member_display (
          room_nid  INTEGER NOT NULL,
          user_nid  INTEGER NOT NULL,
          name      TEXT    NOT NULL,
          PRIMARY KEY (room_nid, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE room_unread (
          room_nid        INTEGER NOT NULL,
          thread          INTEGER NOT NULL,       -- UnreadScope
          root_nid        INTEGER NOT NULL,       -- -1 unless thread = 3
          unread          INTEGER NOT NULL,
          notify          INTEGER NOT NULL,
          highlight       INTEGER NOT NULL,
          certainty       INTEGER NOT NULL,       -- bitset of UnreadUncertaintyCause; 0 = exact
          marked_unread   INTEGER NOT NULL,       -- MarkedUnread
          PRIMARY KEY (room_nid, thread, root_nid),
          CHECK ((thread = 3) = (root_nid <> -1))
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE room_list_entry (
          room_nid   INTEGER PRIMARY KEY,
          section    INTEGER NOT NULL,            -- ListSection
          sort_key   BLOB    NOT NULL
        ) STRICT
        """,
        "CREATE UNIQUE INDEX room_list_order ON room_list_entry (sort_key)",
        userTag,
        userTagOrder,
        listRekey,
        """
        CREATE TABLE space_edge (
          parent_nid  INTEGER NOT NULL,
          child_nid   INTEGER NOT NULL,
          origin      INTEGER NOT NULL,           -- EdgeOrigin
          order_str   TEXT,                       -- present iff valid
          edge_ts     INTEGER NOT NULL,
          PRIMARY KEY (parent_nid, child_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE space_closure (
          space_nid  INTEGER NOT NULL,
          room_nid   INTEGER NOT NULL,
          depth      INTEGER NOT NULL,
          PRIMARY KEY (space_nid, room_nid)
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// Finds predecessors of a changed room without walking every summary.
    static let successorIndex: StaticString = "CREATE INDEX room_summary_successor ON room_summary (successor_nid) WHERE successor_nid IS NOT NULL"

    /// Rooms in a tag, with their display order.
    static let userTag: StaticString = """
        CREATE TABLE room_user_tag (
          tag_name   TEXT    NOT NULL,
          room_nid   INTEGER NOT NULL,
          sort_key   BLOB    NOT NULL,            -- the tag's order, activity and room (DC 10.5)
          PRIMARY KEY (room_nid, tag_name)
        ) STRICT, WITHOUT ROWID
        """

    /// Ordered seeks within one tag.
    static let userTagOrder: StaticString = "CREATE UNIQUE INDEX room_user_tag_order ON room_user_tag (tag_name, sort_key)"

    /// Rooms still awaiting a sort key rebuild.
    static let listRekey: StaticString = "CREATE TABLE room_list_rekey (room_nid INTEGER PRIMARY KEY) STRICT"
}
