extension E2EETables {
    /// EI 1.5: tracked users and their device lists, devices, cross-signing keys, identity pins and the
    /// private keys this device holds (EI 1.14, 1.23, 1.25).
    ///
    /// Deleted devices are kept for attribution (`listing`), and a device whose keys the server changed keeps
    /// its first keys with `conflict` set. The `CHECK`s pin `fresh_seq` to `applied_gen` and `previous_key`
    /// to the two changed pin states.
    static let devicesAndTrust: [StaticString] = [
        """
        CREATE TABLE tracked_user (
          user_nid       INTEGER PRIMARY KEY,
          tracking       INTEGER NOT NULL,     -- Tracking: 1 tracked, 2 untracked
          list_state     INTEGER NOT NULL,     -- DeviceListState: 1 neverQueried, 2 fresh, 3 dirty, 4 failing
          dirty_gen      INTEGER NOT NULL,     -- +1 on every dirty mark
          applied_gen    INTEGER,              -- dirty_gen covered by the last applied query
          fresh_seq      INTEGER,              -- commit of the last applied query
          validated_at   INTEGER,              -- ServerInstant ms of the last applied query
          failures       INTEGER NOT NULL,     -- consecutive failed queries
          CHECK ((applied_gen IS NULL) = (fresh_seq IS NULL))
        ) STRICT
        """,
        """
        CREATE TABLE device (
          user_nid       INTEGER NOT NULL,
          device_id      TEXT    NOT NULL,
          ed25519        BLOB    NOT NULL,
          curve25519     BLOB    NOT NULL,
          signed_json    BLOB    NOT NULL,     -- raw device_keys object as received
          listing        INTEGER NOT NULL,     -- DeviceListing: 1 listed, 2 deleted
          conflict       INTEGER NOT NULL,     -- KeyConflict: 1 none, 2 serverChangedKeys
          first_seen_seq INTEGER NOT NULL,
          PRIMARY KEY (user_nid, device_id)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX device_by_curve ON device (curve25519)",
        """
        CREATE TABLE cross_signing_key (
          user_nid       INTEGER NOT NULL,
          usage          INTEGER NOT NULL,     -- KeyUsage: 1 master, 2 selfSigning, 3 userSigning
          public_key     BLOB    NOT NULL,
          signed_json    BLOB    NOT NULL,
          validity       INTEGER NOT NULL,     -- SignatureCheck: 1 valid, 2 invalid
          PRIMARY KEY (user_nid, usage)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE identity_pin (
          user_nid       INTEGER PRIMARY KEY,
          master_key     BLOB    NOT NULL,
          state          INTEGER NOT NULL,     -- PinState: 1 pinned, 2 verified, 3 changedUnacknowledged, 4 verifiedThenChanged
          previous_key   BLOB,
          CHECK ((state IN (3, 4)) = (previous_key IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE private_key (
          usage          INTEGER PRIMARY KEY,  -- PrivateKeyUsage
          secret         BLOB    NOT NULL,     -- sealed
          public_key     BLOB    NOT NULL,     -- derived public key, compared with the published one
          source         INTEGER NOT NULL      -- KeySource
        ) STRICT
        """,
    ]
}
