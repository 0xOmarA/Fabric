extension E2EETables {
    /// EI 1.5: the Olm account, one-time and fallback keys with the last authoritative server count, Olm
    /// sessions, the re-delivery digests and the channel-repair rate limit (EI 1.13, 1.15).
    ///
    /// `next_key_counter` is never reused and never decremented (T1); it jumps to the next multiple of 2^32 at
    /// a boot-session change (EI 1.7). The two `CHECK`s of `prekey` pin `batch_id` to the generated and
    /// uploading states and `superseded_at` to the superseded state.
    static let olm: [StaticString] = [
        """
        CREATE TABLE olm_account (
          id                INTEGER PRIMARY KEY CHECK (id = 1),
          curve25519        BLOB    NOT NULL,  -- identity public key
          ed25519           BLOB    NOT NULL,  -- device signing public key
          secrets           BLOB    NOT NULL,  -- sealed OlmAccountSecrets
          next_key_counter  INTEGER NOT NULL,  -- next one-time or fallback key ID
          device_keys       BLOB    NOT NULL,  -- exact signed device_keys bytes
          device_keys_state INTEGER NOT NULL   -- Publication
        ) STRICT
        """,
        """
        CREATE TABLE prekey (
          key_id         TEXT    PRIMARY KEY,  -- 11-character Base64 counter (V7)
          kind           INTEGER NOT NULL,     -- PreKeyKind
          public_key     BLOB    NOT NULL,
          secret         BLOB    NOT NULL,     -- sealed Curve25519 private key
          state          INTEGER NOT NULL,     -- PreKeyState
          batch_id       BLOB,                 -- upload intent while generated or uploading
          signed_json    BLOB    NOT NULL,     -- exact signed object bytes that are (or will be) uploaded
          superseded_at  INTEGER,              -- ServerInstant ms when a replacement fallback was published
          created_seq    INTEGER NOT NULL,
          CHECK ((state IN (1, 2)) = (batch_id IS NOT NULL)),
          CHECK ((state = 4) = (superseded_at IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX prekey_by_state ON prekey (kind, state)",
        """
        CREATE TABLE otk_report (
          id             INTEGER PRIMARY KEY CHECK (id = 1),
          signed_count   INTEGER NOT NULL,     -- unclaimed signed_curve25519 keys on the server
          source         INTEGER NOT NULL,     -- CountSource: 1 syncResponse, 2 uploadResponse
          observed_seq   INTEGER NOT NULL,     -- commit that recorded it
          confirm_state  INTEGER NOT NULL      -- CountConfirmation: 1 none, 2 requested
        ) STRICT
        """,
        """
        CREATE TABLE olm_session (
          session_id     TEXT    PRIMARY KEY,
          peer_curve     BLOB    NOT NULL,     -- peer identity key
          state          BLOB    NOT NULL,     -- sealed OlmSessionState
          origin         INTEGER NOT NULL,     -- OlmOrigin
          last_used_seq  INTEGER NOT NULL,     -- commit of creation or of the last successful decryption (S10)
          row_version    INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX olm_session_by_peer ON olm_session (peer_curve, last_used_seq DESC)",
        """
        CREATE TABLE olm_seen (
          digest         BLOB    PRIMARY KEY,  -- SHA-256(sender curve | message type | ciphertext body)
          seen_seq       INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE olm_repair (
          peer_curve     BLOB    PRIMARY KEY,
          last_repair_at INTEGER NOT NULL,     -- ServerInstant ms
          intent_id      BLOB                  -- repair intent in flight
        ) STRICT, WITHOUT ROWID
        """,
    ]
}
