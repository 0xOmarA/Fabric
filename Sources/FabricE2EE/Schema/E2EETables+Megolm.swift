extension E2EETables {
    /// EI 1.5: outbound Megolm sessions, the key-distribution outbox and its deferred recipients, and the
    /// inbound session store (EI 1.17 to 1.19, 1.21).
    ///
    /// `outbound_megolm` keeps at most one session per room; `retirement` is the only state `encrypt` checks
    /// (EI 1.19). The `key_share` `CHECK`s tie `batch_id` to the encrypted and sent states and
    /// `withheld_code` to the two withheld states. `inbound_megolm.session_nid` is `AUTOINCREMENT` so it is
    /// never reused (see `E2EEModule`).
    static let megolm: [StaticString] = [
        """
        CREATE TABLE outbound_megolm (
          room_nid       INTEGER PRIMARY KEY,  -- at most one active session per room
          session_id     TEXT    NOT NULL UNIQUE,
          state          BLOB    NOT NULL,     -- sealed MegolmOutboundState
          initial_key    BLOB    NOT NULL,     -- sealed session key at index 0 (late shares, own inbound copy)
          created_at     INTEGER NOT NULL,     -- ServerInstant ms
          messages       INTEGER NOT NULL,
          rotation       BLOB    NOT NULL,     -- RotationSettings snapshot from m.room.encryption
          retirement     INTEGER NOT NULL,     -- SessionRetirement
          shared_history INTEGER NOT NULL,     -- SharedHistory
          row_version    INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE key_share (
          session_id     TEXT    NOT NULL,
          user_nid       INTEGER NOT NULL,
          device_id      TEXT    NOT NULL,
          state          INTEGER NOT NULL,     -- ShareState: 1 pending, 2 encrypted, 3 sent, 4 withheld, 5 withheldRetrying
          from_index     INTEGER NOT NULL,     -- first message index this device is entitled to
          batch_id       BLOB,                 -- to-device intent carrying the ciphertext (states 2, 3) or notice (4)
          withheld_code  TEXT,                 -- WithheldCode raw value (states 4, 5)
          PRIMARY KEY (session_id, user_nid, device_id),
          CHECK ((state IN (2, 3)) = (batch_id IS NOT NULL AND withheld_code IS NULL)),
          CHECK ((state IN (4, 5)) = (withheld_code IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX key_share_open ON key_share (state, session_id)",
        """
        CREATE TABLE deferred_recipient (
          session_id     TEXT    NOT NULL,
          user_nid       INTEGER NOT NULL,
          from_index     INTEGER NOT NULL,     -- first message index the user is entitled to
          PRIMARY KEY (session_id, user_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE inbound_megolm (
          session_nid     INTEGER PRIMARY KEY AUTOINCREMENT,  -- internal, never reused; keys megolm_index_use
          session_id      TEXT    NOT NULL UNIQUE,
          room_nid        INTEGER NOT NULL,
          sender_curve    BLOB    NOT NULL,    -- creator device identity key
          sender_user_nid INTEGER NOT NULL,    -- owner of the creator device per the delivering channel
          claimed_ed25519 BLOB    NOT NULL,
          signing_key     BLOB    NOT NULL,    -- Megolm session Ed25519 key
          first_index     INTEGER NOT NULL,
          ratchet         BLOB    NOT NULL,    -- sealed ratchet at first_index
          capability      INTEGER NOT NULL,    -- SessionProvenance code of the copy that gave first_index
          provenance      INTEGER NOT NULL,    -- best SessionProvenance seen (authenticity)
          provenance_ref  BLOB    NOT NULL,    -- encoded provenance payload
          shared_history  INTEGER NOT NULL,    -- SharedHistory
          backed_up_gen   INTEGER,             -- backup generation holding this copy; NULL never uploaded
          row_version     INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX inbound_megolm_by_room ON inbound_megolm (room_nid)",
        "CREATE INDEX inbound_megolm_by_backup ON inbound_megolm (backed_up_gen)",
        """
        CREATE TABLE megolm_index_use (
          session_nid    INTEGER NOT NULL,     -- inbound_megolm.session_nid
          message_index  INTEGER NOT NULL,
          event_digest   BLOB    NOT NULL,     -- first 8 bytes of SHA-256 over the event ID
          PRIMARY KEY (session_nid, message_index)
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// EI 1.5: decrypted payloads, the undecryptable index, withheld notices and re-decryption marks
    /// (EI 1.20, backbone 2.3).
    ///
    /// `undecryptable.session_id` is `NULL` only when the event names no session (an unsupported algorithm).
    static let decryption: [StaticString] = [
        """
        CREATE TABLE decrypted_event (
          event_nid       INTEGER PRIMARY KEY,
          room_nid        INTEGER NOT NULL,
          session_id      TEXT    NOT NULL,
          message_index   INTEGER NOT NULL,
          payload         BLOB    NOT NULL,    -- sealed DecryptedPayload, m.relates_to removed (S7)
          sender_evidence BLOB    NOT NULL,    -- device keys of the sending device at decryption
          decrypted_seq   INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX decrypted_event_by_session ON decrypted_event (session_id)",
        """
        CREATE TABLE undecryptable (
          event_nid      INTEGER PRIMARY KEY,
          room_nid       INTEGER NOT NULL,
          session_id     TEXT,                 -- NULL only when the event names no session
          sender_nid     INTEGER NOT NULL,
          reason         INTEGER NOT NULL,     -- UndecryptableReason code
          reason_detail  BLOB,                 -- encoded case payload
          priority       INTEGER NOT NULL,     -- RedecryptPriority: 1 focused, 2 summary, 3 notifyCandidate, 4 background
          first_seq      INTEGER NOT NULL
        ) STRICT
        """,
        "CREATE INDEX undecryptable_by_session ON undecryptable (session_id)",
        // The `m.room_key.withheld` notices received, one per session, to-device sender (`sender_nid`, the user ID the
        // server attaches) and channel (`via`): a notice is read only for the events of that user, so another member's
        // notice about someone else's session labels nothing (EI 1.20).
        """
        CREATE TABLE withheld_notice (
          session_id     TEXT    NOT NULL,
          sender_nid     INTEGER NOT NULL,     -- the to-device sender
          via            INTEGER NOT NULL,     -- WithheldVia: 1 in clear or another device's Olm channel, 2 the creating device's
          code           TEXT    NOT NULL,     -- WithheldCode raw value
          received_seq   INTEGER NOT NULL,
          PRIMARY KEY (session_id, sender_nid, via)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE redecrypt_mark (
          session_id     TEXT    PRIMARY KEY,
          priority       INTEGER NOT NULL,
          marked_seq     INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX redecrypt_mark_order ON redecrypt_mark (priority, marked_seq)",
    ]

    /// Version 10 to 11: no notice kept before recorded who sent it, so none is known to come from its session's sender;
    /// they are dropped and the table is rebuilt with `sender_nid` and `via`, in the same text as `megolm` creates it
    /// (literals in both lists: the statement-plan suite builds its store from the literals it finds, and
    /// `everyFixtureSchemaEqualsItsModulesDDL` holds a store at this version to the creation DDL). `IF EXISTS` keeps the
    /// step whole on a store without the table, which no store at version 10 is. The events labelled withheld go back to
    /// waiting for their key (reason 1), which the key requests' and the backup's retries ask for.
    static let withheldNoticeFromSenderStep: [StaticString] = [
        "DROP TABLE IF EXISTS withheld_notice",
        """
        CREATE TABLE withheld_notice (
          session_id     TEXT    NOT NULL,
          sender_nid     INTEGER NOT NULL,     -- the to-device sender
          via            INTEGER NOT NULL,     -- WithheldVia: 1 in clear or another device's Olm channel, 2 the creating device's
          code           TEXT    NOT NULL,     -- WithheldCode raw value
          received_seq   INTEGER NOT NULL,
          PRIMARY KEY (session_id, sender_nid, via)
        ) STRICT, WITHOUT ROWID
        """,
        "UPDATE undecryptable SET reason = 1, reason_detail = NULL WHERE reason = 4",
    ]
}
