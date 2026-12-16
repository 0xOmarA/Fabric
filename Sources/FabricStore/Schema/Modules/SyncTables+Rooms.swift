extension SyncTables {
    /// DC 3.2: the stream position, per-room metadata, current state, members, encryption, invites and
    /// server hints.
    ///
    /// `accepted_invite_token` (DC 9.9, backbone 10.6 change record of AG:members) holds, per room, every
    /// `third_party_invite.signed.token` seen in an `m.room.member` event or its `unsigned.prev_content`, from any path
    /// that ingests member events (sync state and timeline, `/members`, `/state`, scrollback, `/context`). A token is
    /// never removed while the room is kept; the forgotten room's deletion drops the set. A pending third-party
    /// invitation is an `m.room.third_party_invite` whose state key is not in the set (DESIGN 3.13's Invited group).
    ///
    /// `held_room` keeps a room the user was removed or banned from in the room list until it is forgotten or removed
    /// from the list (DC 10.5, owner decision 16, answer 18): the kind, the sender of the membership event and its
    /// stated reason, as the room list, the Conversation menu, Details and the composer bar show them.
    ///
    /// `room_encryption`'s `rotation_period_ms` and `rotation_period_msgs` (backbone 10.6, CR-W2-1) hold the
    /// rotation limits of the room's first valid `m.room.encryption`, captured when the room becomes encrypted.
    /// A redaction rewrites the settings event's stored bytes in place (DC 8.7), so limits read back from those
    /// bytes would fall to the spec defaults and anyone allowed to redact could weaken Megolm rotation; the
    /// stored limits keep "the settings of the first event" (DC 9.4).
    ///
    /// `room_member` carries each member's user ID so `room_member_by_membership` lists a room's heroes in user-ID
    /// order with a bounded read, and `room_member_count` keeps the room's joined plus invited count, written by
    /// the state writer with each member row, so a room's name never counts its members (DC 10.2, Law 11).
    ///
    /// `room_parts_coverage` (a W6.1 change record, backbone 10.6) keeps a room's member coverage from before the
    /// first state part of a stream delta applied in parts (DC 6.4 step 5a), so the room's final part restores it
    /// even when the response was requested again after a kill between parts, by which time `room_meta` holds the
    /// first part's `partial`. A row exists only while a response from the stored position is being applied: every
    /// write of `sync_position` empties the table.
    ///
    /// `sync_position.received_boot` and `received_ns` (BB CR-W13-4) are the machine receipt of the response whose
    /// `next_batch` is `token` (`MachineReceipt`), so the next owner's response from that token has an observation
    /// window (backbone 2.3); they are absent without a token and when the boot session could not be read.
    ///
    /// Changing this DDL without a version bump is allowed only while `sync`'s version is unreleased, and then
    /// every account-store fixture is regenerated: `everyFixtureSchemaEqualsItsModulesDDL` fails on any
    /// fixture whose schema differs from what the modules create at its catalog's versions.
    static let positionAndRooms: [StaticString] = [
        """
        CREATE TABLE sync_position (
          id                INTEGER PRIMARY KEY CHECK (id = 1),
          stream_phase      INTEGER NOT NULL,   -- StreamPhase
          token             TEXT,               -- present iff streaming
          continuity_epoch  INTEGER NOT NULL,
          filter_digest     BLOB    NOT NULL,
          received_boot     BLOB,               -- boot session of the receipt of the response that wrote token
          received_ns       INTEGER,            -- the machine's continuous clock since boot at that receipt
          CHECK ((stream_phase = 2) = (token IS NOT NULL)),
          CHECK ((received_boot IS NULL) = (received_ns IS NULL)),
          CHECK (received_boot IS NULL OR token IS NOT NULL)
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
        heldRoom,
        """
        CREATE TABLE room_parts_coverage (
          room_nid               INTEGER PRIMARY KEY,
          member_coverage        INTEGER NOT NULL,  -- MemberCoverage
          member_coverage_commit INTEGER NOT NULL,
          member_partial_reason  INTEGER,           -- UnknownReason code; present iff partial
          CHECK ((member_coverage = 1) = (member_partial_reason IS NOT NULL))
        ) STRICT
        """,
        acceptedInviteToken,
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
        "CREATE INDEX room_state_by_commit ON room_state (room_nid, written_commit, type)",
        """
        CREATE TABLE room_member (
          room_nid        INTEGER NOT NULL,
          user_nid        INTEGER NOT NULL,
          user_id         TEXT    NOT NULL,       -- user_ref.user_id of user_nid, the hero order (DC 10.2)
          membership      INTEGER NOT NULL,       -- Membership
          display_name    TEXT,                   -- present iff the content has a string displayname
          avatar_mxc      TEXT,                   -- present iff the content has a valid mxc avatar_url
          name_fold       TEXT,                   -- DisplayNames.key of display_name; present iff it has something visible (version 12)
          PRIMARY KEY (room_nid, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX room_member_by_user ON room_member (user_nid, membership)",
        "CREATE INDEX room_member_by_membership ON room_member (room_nid, membership, user_id)",
        "CREATE INDEX room_member_by_name ON room_member (room_nid, display_name, membership)",
        """
        CREATE TABLE room_member_count (
          room_nid  INTEGER PRIMARY KEY,
          present   INTEGER NOT NULL,             -- rows of room_member that are join or invite, the user's included
          CHECK (present >= 0)
        ) STRICT
        """,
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
          rotation_period_ms   INTEGER,           -- present iff encrypted and the settings event stated it
          rotation_period_msgs INTEGER,           -- present iff encrypted and the settings event stated it
          CHECK ((state = 2) = (algorithm IS NOT NULL)),
          CHECK ((state = 2) = (settings_event_nid IS NOT NULL)),
          CHECK (state = 2 OR downgrade = 1),
          CHECK (state = 2 OR (rotation_period_ms IS NULL AND rotation_period_msgs IS NULL))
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

    /// Keeps removed or banned rooms in the list until the user dismisses them.
    static let heldRoom: StaticString = """
        CREATE TABLE held_room (
          room_nid      INTEGER PRIMARY KEY,
          kind          INTEGER NOT NULL,         -- HeldKind
          sender_nid    INTEGER NOT NULL,
          reason        TEXT,                     -- present iff the membership event states a string reason
          held_commit   INTEGER NOT NULL
        ) STRICT
        """

    /// Suppresses invitations already accepted through a third party.
    static let acceptedInviteToken: StaticString = """
        CREATE TABLE accepted_invite_token (
          room_nid   INTEGER NOT NULL,
          token      TEXT    NOT NULL,            -- third_party_invite.signed.token of a member event or its prev_content
          PRIMARY KEY (room_nid, token)
        ) STRICT, WITHOUT ROWID
        """
}
