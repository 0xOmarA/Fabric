extension SyncTables {
    /// DC 3.2: the stream position, per-room metadata, current state, members, encryption, invites and
    /// server hints.
    static let positionAndRooms: [StaticString] = [
        """
        CREATE TABLE sync_position (
          id                INTEGER PRIMARY KEY CHECK (id = 1),
          stream_phase      INTEGER NOT NULL,   -- StreamPhase
          token             TEXT,               -- present iff streaming
          continuity_epoch  INTEGER NOT NULL,
          filter_digest     BLOB    NOT NULL,
          CHECK ((stream_phase = 2) = (token IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE room_meta (
          room_nid               INTEGER PRIMARY KEY,
          own_membership         INTEGER NOT NULL,  -- OwnMembership
          membership_epoch       INTEGER NOT NULL,
          room_epoch             INTEGER NOT NULL,
          live_state             INTEGER NOT NULL,  -- LiveState
          live_epoch             INTEGER,           -- present iff continuous
          state_coverage         INTEGER NOT NULL,  -- StateCoverage
          state_stale_reason     INTEGER,           -- StaleReason; present iff stale
          state_coverage_commit  INTEGER NOT NULL,
          member_coverage        INTEGER NOT NULL,  -- MemberCoverage
          member_coverage_commit INTEGER NOT NULL,
          member_partial_reason  INTEGER,           -- UnknownReason code; present iff partial
          bootstrap              INTEGER NOT NULL,  -- RoomBootstrap
          last_stream_commit     INTEGER NOT NULL,
          live_gap_seq           INTEGER NOT NULL,
          CHECK ((live_state = 2) = (live_epoch IS NOT NULL)),
          CHECK ((state_coverage = 3) = (state_stale_reason IS NOT NULL)),
          CHECK ((member_coverage = 1) = (member_partial_reason IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE room_state (
          room_nid        INTEGER NOT NULL,
          type            TEXT    NOT NULL,
          state_key       TEXT    NOT NULL,
          event_nid       INTEGER NOT NULL,
          validity        INTEGER NOT NULL,       -- StateContentValidity
          source          INTEGER NOT NULL,       -- StateSource
          written_commit  INTEGER NOT NULL,
          PRIMARY KEY (room_nid, type, state_key)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE room_member (
          room_nid        INTEGER NOT NULL,
          user_nid        INTEGER NOT NULL,
          membership      INTEGER NOT NULL,       -- Membership
          display_name    TEXT,                   -- present iff the content has a string displayname
          avatar_mxc      TEXT,                   -- present iff the content has a valid mxc avatar_url
          name_fold       TEXT,                   -- present iff display_name
          PRIMARY KEY (room_nid, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX room_member_by_user ON room_member (user_nid, membership)",
        "CREATE INDEX room_member_by_membership ON room_member (room_nid, membership)",
        """
        CREATE TABLE member_profile_seen (
          room_nid    INTEGER NOT NULL,
          user_nid    INTEGER NOT NULL,
          content     BLOB    NOT NULL,
          event_nid   INTEGER,                    -- present iff the server returned the event envelope
          seen_commit INTEGER NOT NULL,
          PRIMARY KEY (room_nid, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE room_encryption (
          room_nid           INTEGER PRIMARY KEY,
          state              INTEGER NOT NULL,    -- RoomEncryptionState
          confirmed_by       INTEGER NOT NULL,    -- EncryptionEvidence
          confirmed_commit   INTEGER NOT NULL,
          algorithm          TEXT,                -- present iff encrypted
          settings_event_nid INTEGER,             -- present iff encrypted
          downgrade          INTEGER NOT NULL,    -- DowngradeObservation
          CHECK ((state = 2) = (algorithm IS NOT NULL)),
          CHECK ((state = 2) = (settings_event_nid IS NOT NULL)),
          CHECK (state = 2 OR downgrade = 1)
        ) STRICT
        """,
        """
        CREATE TABLE room_invite (
          room_nid         INTEGER PRIMARY KEY,
          kind             INTEGER NOT NULL,      -- StrippedKind
          stripped         BLOB    NOT NULL,
          inviter_nid      INTEGER,               -- present iff the stripped state names the inviter
          digest           BLOB    NOT NULL,
          received_commit  INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE invite_dismissal (
          room_nid INTEGER PRIMARY KEY,
          digest   BLOB    NOT NULL,
          reason   INTEGER NOT NULL               -- DismissReason
        ) STRICT
        """,
        """
        CREATE TABLE server_hint (
          room_nid             INTEGER PRIMARY KEY,
          heroes               BLOB,              -- present iff the server sent m.heroes
          joined_count         INTEGER,           -- present iff sent
          invited_count        INTEGER,           -- present iff sent
          notification_count   INTEGER,           -- present iff sent
          highlight_count      INTEGER,           -- present iff sent
          updated_commit       INTEGER NOT NULL
        ) STRICT
        """,
    ]
}
