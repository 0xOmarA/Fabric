extension NotifyModule {
    /// A settled invitation remains read, with its current room visibility governing whether a source can be opened.
    static let versionSeven: [StaticString] = [
        "ALTER TABLE activity_occurrence ADD COLUMN invitation_outcome INTEGER NOT NULL DEFAULT 0 CHECK (invitation_outcome IN (0, 1, 2))",
        "DROP VIEW activity_visible",
        """
        CREATE VIEW activity_visible AS
        SELECT o.occurrence_id, o.room_nid, o.target_nid, o.actor_nid, o.root_nid,
          o.reasons, o.origin_ts, o.group_key, o.reaction, coalesce(a.cleared, 0) AS cleared, o.invitation_outcome,
          CASE
            WHEN o.invitation_outcome <> 0 OR a.cleared = 1 OR a.manual_read = 1 THEN 0
            WHEN a.manual_read = 0 AND coalesce(o.receipt_key, X'') <= coalesce(a.read_baseline, X'') THEN 1
            WHEN o.receipt_key IS NOT NULL AND o.receipt_key >= o.attention_key THEN 0
            ELSE o.initially_unread
          END AS unread
        FROM activity_occurrence AS o
        JOIN room_meta AS m ON m.room_nid = o.room_nid
        LEFT JOIN activity_attention AS a ON a.occurrence_id = o.occurrence_id
        LEFT JOIN event AS e ON e.event_nid = o.target_nid
        LEFT JOIN event AS source ON source.event_nid = o.event_nid
        WHERE (o.invitation_outcome <> 0 OR (m.membership_epoch = o.membership_epoch AND
          ((o.event_nid IS NULL AND m.own_membership = 2)
          OR (m.own_membership = 1 AND e.redaction = 1 AND source.redaction = 1))))
          AND NOT EXISTS (SELECT 1 FROM ignored_user AS i WHERE i.user_nid = o.actor_nid OR i.user_nid = e.sender_nid)
        """,
    ]

    /// Durable inbox facts and local attention. Identity uses the source reference, and previews resolve from
    /// current accessible content instead of copying message plaintext into the inbox.
    static let versionFour: [StaticString] = [
        """
        CREATE TABLE activity_occurrence (
          occurrence_id    TEXT PRIMARY KEY,
          room_nid         INTEGER NOT NULL,
          event_nid        INTEGER,
          target_nid       INTEGER,
          actor_nid        INTEGER,
          root_nid         INTEGER,
          reasons          INTEGER NOT NULL CHECK (reasons > 0),
          origin_ts        INTEGER NOT NULL,
          group_key        TEXT NOT NULL,
          membership_epoch INTEGER NOT NULL,
          attention_key    BLOB,
          receipt_key      BLOB,
          reaction           TEXT,
          initially_unread INTEGER NOT NULL CHECK (initially_unread IN (0, 1)),
          UNIQUE (room_nid, event_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE activity_attention (
          occurrence_id TEXT PRIMARY KEY,
          cleared       INTEGER NOT NULL DEFAULT 0 CHECK (cleared IN (0, 1)),
          manual_read   INTEGER CHECK (manual_read IN (0, 1)),
          read_baseline BLOB
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE VIEW activity_visible AS
        SELECT o.occurrence_id, o.room_nid, o.target_nid, o.actor_nid, o.root_nid,
          o.reasons, o.origin_ts, o.group_key, o.reaction, coalesce(a.cleared, 0) AS cleared,
          CASE
            WHEN a.cleared = 1 OR a.manual_read = 1 THEN 0
            WHEN a.manual_read = 0 AND coalesce(o.receipt_key, X'') <= coalesce(a.read_baseline, X'') THEN 1
            WHEN o.receipt_key IS NOT NULL AND o.receipt_key >= o.attention_key THEN 0
            ELSE o.initially_unread
          END AS unread
        FROM activity_occurrence AS o
        JOIN room_meta AS m ON m.room_nid = o.room_nid AND m.membership_epoch = o.membership_epoch
        LEFT JOIN activity_attention AS a ON o.occurrence_id = a.occurrence_id
        LEFT JOIN event AS e ON e.event_nid = o.target_nid
        LEFT JOIN event AS source ON source.event_nid = o.event_nid
        WHERE ((o.event_nid IS NULL AND m.own_membership = 2)
          OR (m.own_membership = 1 AND e.redaction = 1 AND source.redaction = 1))
          AND NOT EXISTS (SELECT 1 FROM ignored_user AS i WHERE i.user_nid = o.actor_nid OR i.user_nid = e.sender_nid)
        """,
        "CREATE INDEX activity_occurrence_time ON activity_occurrence (origin_ts DESC, occurrence_id DESC)",
        "CREATE INDEX activity_occurrence_room ON activity_occurrence (room_nid, root_nid, attention_key)",
        "CREATE INDEX activity_occurrence_group ON activity_occurrence (group_key, origin_ts DESC, occurrence_id DESC)",
        "CREATE INDEX activity_occurrence_actor ON activity_occurrence (actor_nid)",
        "CREATE INDEX activity_occurrence_target ON activity_occurrence (target_nid)",
        """
        CREATE TABLE activity_thread_follow (
          room_nid INTEGER NOT NULL,
          root_nid INTEGER NOT NULL,
          setting  INTEGER NOT NULL CHECK (setting IN (0, 1)),
          PRIMARY KEY (room_nid, root_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE activity_thread_participation (
          room_nid INTEGER NOT NULL,
          root_nid INTEGER NOT NULL,
          order_key BLOB NOT NULL,
          PRIMARY KEY (room_nid, root_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE activity_room_interest (
          room_nid      INTEGER PRIMARY KEY,
          all_posts     INTEGER CHECK (all_posts IN (0, 1)),
          every_thread  INTEGER CHECK (every_thread IN (0, 1))
        ) STRICT
        """,
        """
        CREATE TABLE activity_sources (
          id           INTEGER PRIMARY KEY CHECK (id = 1),
          direct       INTEGER NOT NULL CHECK (direct IN (0, 1)),
          room_posts   INTEGER NOT NULL CHECK (room_posts IN (0, 1)),
          reminders    INTEGER NOT NULL CHECK (reminders IN (0, 1)),
          suggestions  INTEGER NOT NULL CHECK (suggestions IN (0, 1)),
          count_thread INTEGER NOT NULL CHECK (count_thread IN (0, 1))
        ) STRICT
        """
    ]
}

extension NotifyModule {
    /// Keeps the commit when an occurrence first became eligible, even when its preview or attention changes later.
    static let versionSix: [StaticString] = [
        "ALTER TABLE activity_occurrence ADD COLUMN first_seen_commit INTEGER NOT NULL DEFAULT 0 CHECK (first_seen_commit >= 0)",
    ]

    /// Sealed definitions of built-in and custom Activity views.
    static let versionFive: [StaticString] = [
        """
        CREATE TABLE activity_view (
          view_id TEXT PRIMARY KEY,
          position INTEGER NOT NULL,
          definition BLOB NOT NULL,
          dense INTEGER NOT NULL CHECK (dense IN (0, 1)),
          hidden INTEGER NOT NULL CHECK (hidden IN (0, 1)),
          deleted INTEGER NOT NULL CHECK (deleted IN (0, 1))
        ) STRICT, WITHOUT ROWID
        """
    ]
}
