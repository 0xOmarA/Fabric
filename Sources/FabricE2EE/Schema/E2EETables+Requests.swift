extension E2EETables {
    /// EI 1.5: outgoing key requests, incoming key and secret requests from own devices, outgoing secret
    /// requests and verification flows (EI 1.22, 1.24).
    ///
    /// One outgoing request exists per session and one secret request per secret name (C68); a flow's
    /// `peer_device` stays `NULL` until a device answers a to-device fan-out.
    static let requestsAndVerification: [StaticString] = [
        """
        CREATE TABLE key_request (
          session_id     TEXT    PRIMARY KEY,  -- one request per session
          request_id     TEXT    NOT NULL UNIQUE,
          room_nid       INTEGER NOT NULL,
          state          INTEGER NOT NULL,     -- RequestState: 1 pending, 2 sent, 3 fulfilled, 4 cancelled, 5 cancelling
          intent_id      BLOB
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE incoming_request (
          requester      TEXT    NOT NULL,     -- requesting device ID
          request_id     TEXT    NOT NULL,
          kind           INTEGER NOT NULL,     -- IncomingRequestKind: 1 roomKey, 2 secret
          subject        BLOB    NOT NULL,     -- session ID or secret name
          state          INTEGER NOT NULL,     -- IncomingState: 1 open, 2 answered, 3 refused, 4 cancelled, 5 answering, 6 undelivered
          PRIMARY KEY (requester, request_id)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE secret_request (
          secret_name    TEXT    PRIMARY KEY,
          request_id     TEXT    NOT NULL UNIQUE,
          state          INTEGER NOT NULL,     -- RequestState
          targets        BLOB    NOT NULL,     -- encoded device IDs asked
          intent_id      BLOB
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE verification_flow (
          flow_id        TEXT    PRIMARY KEY,  -- transaction_id or request event ID
          transport      INTEGER NOT NULL,     -- FlowTransport: 1 toDevice, 2 inRoom
          peer_user_nid  INTEGER NOT NULL,
          peer_device    TEXT,                 -- NULL until a device answers
          role           INTEGER NOT NULL,     -- FlowRole: 1 initiator, 2 responder
          phase          BLOB    NOT NULL,     -- sealed encoded VerificationState
          pinned_keys    BLOB    NOT NULL,     -- keys fixed at the start
          expires_at     INTEGER NOT NULL,     -- ServerInstant ms (S9)
          outcome        INTEGER,              -- VerificationOutcome code once terminal
          outcome_detail BLOB
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// EI 1.5: backup state and resumable restore progress, the identity-operation journal and received
    /// history bundles (EI 1.27, 1.28, 1.30).
    ///
    /// `backup_state.version` and `auth_data` are present exactly when the version is known (read state 4, `unusable`,
    /// from module version 15, keeps the version without auth data);
    /// `identity_operation.keys_at_risk` is present exactly when the operation ended `consentRequired` (code 1013),
    /// whose answer names that count (EI 1.27, C73).
    static let backupAndJournal: [StaticString] = [
        """
        CREATE TABLE backup_state (
          id             INTEGER PRIMARY KEY CHECK (id = 1),
          version        TEXT,                 -- current server version as last read; NULL when the server has none
          read_state     INTEGER NOT NULL,     -- BackupReadState: 1 neverRead, 2 known, 3 confirmedAbsent
          auth_data      BLOB,                 -- raw auth_data of version
          trust          INTEGER NOT NULL,     -- BackupTrust code
          generation     INTEGER NOT NULL,     -- BackupGeneration: +1 whenever the version uploaded to changes
          preference     INTEGER NOT NULL,     -- BackupPreference: 1 unset, 2 enabled, 3 disabled
          CHECK ((read_state = 2) = (version IS NOT NULL AND auth_data IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE restore_progress (
          version        TEXT    NOT NULL,
          room_nid       INTEGER NOT NULL,
          state          INTEGER NOT NULL,     -- RestoreRoomState: 1 pending, 2 done, 3 failed
          imported       INTEGER NOT NULL,
          rejected       INTEGER NOT NULL,
          PRIMARY KEY (version, room_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE identity_operation (
          operation_id   BLOB    PRIMARY KEY,  -- equals the intent ID
          kind           INTEGER NOT NULL,     -- IdentityOperationKind
          step           INTEGER NOT NULL,     -- step code of that kind
          material       BLOB    NOT NULL,     -- sealed generated keys and pending secrets
          keys_at_risk   INTEGER,              -- the server's key count a consentRequired end names; NULL otherwise
          CHECK ((step = 1013) = (keys_at_risk IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE pending_bundle (
          room_nid       INTEGER NOT NULL,
          inviter_nid    INTEGER NOT NULL,
          file           BLOB    NOT NULL,     -- EncryptedFile raw bytes
          received_at    INTEGER NOT NULL,     -- ServerInstant ms
          state          INTEGER NOT NULL,     -- BundleState: 1 stored, 2 importing, 3 imported, 4 expired
          PRIMARY KEY (room_nid, inviter_nid)
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// `key_request.asks` and `asked_at`: how many times the timer asked the session again (`KeyRequestRetries`, at most
    /// three) and when, on the homeserver's clock, its request was first seen settled or last asked again. Existing rows
    /// read 0 and `NULL`: the timer stamps them at its first pass, so they count as asked at the first launch after the
    /// upgrade.
    static let keyRequestAsks: [StaticString] = [
        "ALTER TABLE key_request ADD COLUMN asks INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE key_request ADD COLUMN asked_at INTEGER",
    ]
}

extension E2EETables {
    /// Added at module version 16: a received history bundle's `file` (its `EncryptedFile`, whose `key.k` opens the
    /// bundle of room keys) is sealed like a stored session (`CryptoStateCodec` under the store's sealing key, bound to
    /// this table, column and row), and discarded once the bundle is imported or expired. `file_form` says which a row
    /// holds: 1 clear (written before version 16), 2 sealed, 3 discarded (an empty blob). The step marks every row clear,
    /// discards at once the file of every bundle already imported or expired, and leaves the rest for the owner's first
    /// transaction to seal (`PendingBundleStore.sealClearFiles`); on a new store both statements change nothing.
    static let sealedBundleFiles: [StaticString] = [
        "ALTER TABLE pending_bundle ADD COLUMN file_form INTEGER NOT NULL DEFAULT 1",
        "UPDATE pending_bundle SET file = x'', file_form = 3 WHERE state IN (3, 4)",
    ]
}

extension E2EETables {
    /// Added at module version 17: `incoming_request.answer_batch`, the to-device intent carrying an answer while the
    /// request is `answering` (state 5), so the request reads `answered` only once that answer left, and `undelivered`
    /// (state 6) when the intent ended without it (no Olm session to the requester, or the requester no longer trusted
    /// when it was to leave); a request delivered again after that opens again (EI 1.22; the audit's S-5). Every row
    /// written before has none, and no row of an earlier version is in either new state.
    static let incomingAnswers: [StaticString] = [
        "ALTER TABLE incoming_request ADD COLUMN answer_batch BLOB",
    ]
}
