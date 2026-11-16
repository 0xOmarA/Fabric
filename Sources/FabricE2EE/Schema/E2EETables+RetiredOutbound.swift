extension E2EETables {
    /// Added at module version 10 (the audit's A-1): a room's replaced outbound session that some device is still owed,
    /// kept until every owed share is delivered or the device no longer qualifies, at most seven days. A replacement (a
    /// restart, a member leaving, the message limit, the age) once deleted the session with its pending shares, its
    /// `m.no_olm` devices and its deferred recipients, so a device told "the key follows" never got it. The columns are
    /// `outbound_megolm`'s, sealed again under this table's own location; `retired_at` is the homeserver instant of the
    /// replacement. The owed rows stay in `key_share` and `deferred_recipient` under the session's ID.
    static let retiredOutbound: [StaticString] = [
        """
        CREATE TABLE retired_outbound (
          session_id     TEXT    PRIMARY KEY,
          room_nid       INTEGER NOT NULL,
          state          BLOB    NOT NULL,     -- sealed MegolmOutboundState at the replacement (its signing key)
          initial_key    BLOB    NOT NULL,     -- sealed session key at index 0, which late shares advance
          created_at     INTEGER NOT NULL,     -- ServerInstant ms
          messages       INTEGER NOT NULL,
          rotation       BLOB    NOT NULL,     -- RotationSettings snapshot
          shared_history INTEGER NOT NULL,     -- SharedHistory
          retired_at     INTEGER NOT NULL      -- ServerInstant ms of the replacement
        ) STRICT
        """,
        "CREATE INDEX retired_outbound_by_room ON retired_outbound (room_nid)",
    ]
}
