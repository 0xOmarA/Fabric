package import FabricStore

/// PN's account-store schema module `notify` (PN 1.7.1): the notification ledger's decision journal, its
/// recurring-subject counters, catch-up episodes, gap work, rings, alerts and the presented rows the owner's
/// reconciler makes the operating system match.
///
/// The tables are PN 1.7.1's with these implementation changes (change record CR-W7-6, backbone 10.6):
///
/// - `notify_horizon.horizon_key` is compared inclusively: an event whose main-sequence key is greater than
///   or equal to it is eligible. A horizon "after X" stores X's key followed by one zero byte, which sorts
///   strictly between X and every key above X (stored keys never end in a zero byte, DC 7.1); a horizon
///   "just below E" stores E's key itself. Both rules of PN 1.7.3 are then exact, with no key invented
///   inside a dense order.
/// - `notify_horizon.membership_epoch` keeps the room's `room_meta.membership_epoch` when the horizon was set,
///   so an own transition into `joined` (which moves the epoch, DC 9.1) is recognised by comparison and a
///   rejoin after leaving sets a fresh join horizon.
/// - `notify_episode.episode_id` is `AUTOINCREMENT`, so a deleted episode's ID is never reused: candidates keep
///   their episode after it ends, and a fresh episode (a later continuity loss) must never count their grants
///   against its own per-room budget (R3-NOTIFICATIONS-07).
/// - `notify_gap_work.gap_key` keeps the gap's main-sequence key. A gap in main never moves, so when DC
///   deletes a gap by coalescing (the older adjacent gap survives under its own ID, DC 7.3) the survivor is
///   the gap item directly before that key; the ledger re-points the work row there (PN 1.7.7 rule 5).
/// - `notify_candidate.stream_order` is a `BLOB`, not an `INTEGER`: it is DC's main-sequence item key at
///   placement, a byte string compared bytewise (DC 7.1), so it orders candidates exactly as the timeline does.
/// - Five indexes beyond PN 1.7.1's, each serving a bounded read: `notify_candidate_terminal` and
///   `notify_presented_terminal` (the prune's oldest terminal rows), `notify_gap_work_episode` (whether an
///   episode still has gap work), `notify_ring_open` (the open rings) and `notify_candidate_waiting` (the
///   candidates waiting for decryption or context, which the deadline timer reads after every commit, so an idle
///   commit costs the waiting candidates rather than every candidate the account kept, BB CR-W11-24).
///
/// Version 2 adds two tables (created empty by its migration step, schema only):
///
/// - `notify_history` (CR-W7-19): the stored, bounded history of highlight and notify decisions the Mentions list
///   and the Dock's Mentions section read (owner decision 16, answer 17). It is kept apart from `notify_presented`,
///   whose terminal rows `notify.prune` removes after 10,000 decisions, so a mention outlives its notification; it
///   keeps the newest 5,000 records of each kind by the event's `origin_server_ts`, fewer under a smaller store budget
///   (`LedgerRetention`).
/// - `notify_ring_ignored` (CR-W7-21): why the ring of an incoming call invite was suppressed (a public room, the
///   push rules, or an invite for another user), written once in the transaction that decided it, so the timeline
///   can annotate the invite (spec `voip_events.md` "Invitees").
///
/// Every `NULL` is tied to an enum case by a `CHECK`, and every integer code decodes through its Swift enum,
/// an unknown code reading as `corruptRow` (backbone 5.2). `AccountRuntime` (PN) registers the module after
/// DC's, EI's and ES's modules (backbone 10.3).
package enum NotifyModule: SchemaModule {
    /// `notify`.
    package static let id = SchemaModuleID.notify
    /// Version 8 stores Activity replies. Version 7 retains accepted and declined invitation outcomes.
    /// Version 6 records the first eligible commit for a bulk selection. Version 5 stores saved inbox views.
    /// Version 4 adds the independent Activity inbox tables. Version 3: version 2's tables, whose `notify_presented.payload` may hold the text of a message that arrived in clear in
    /// an encrypted room (`NotificationText.messageNotEncrypted`), a tag a build of version 2 cannot decode and would read
    /// as a corrupt row. Version 2: version 1 with `notify_history` and `notify_ring_ignored`.
    package static let currentVersion = SchemaVersion.eighth
    /// Every build that knows the version reads it: version 2's additions are tables an older build never queries, and a
    /// build that knows only version 2 refuses a version 3 store as too new (`schemaTooNew`), so it never meets a payload
    /// it cannot decode.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build that knows the version writes it: no row of an earlier version changes meaning (backbone 3.8 raises the
    /// floor only for that).
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of PN 1.7.1 with the changes above, and the indexes the ledger's reads seek.
    package static let creation: [StaticString] = versionOne + versionTwo + versionFour + versionFive + versionSix + versionSeven + versionEight
    /// The tables of version 1.
    package static let versionOne: [StaticString] = [
        """
        CREATE TABLE notify_state (
          id                 INTEGER PRIMARY KEY CHECK (id = 1),
          next_decision_seq  INTEGER NOT NULL,
          store_tag          TEXT    NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE notify_prefs (
          id                  INTEGER PRIMARY KEY CHECK (id = 1),
          device_delivery     INTEGER NOT NULL,
          privacy             INTEGER NOT NULL,
          receipt_visibility  INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE notify_horizon (
          room_nid          INTEGER PRIMARY KEY,
          horizon_key       BLOB    NOT NULL,
          cause             INTEGER NOT NULL,
          set_commit        INTEGER NOT NULL,
          membership_epoch  INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE notify_candidate (
          room_nid         INTEGER NOT NULL,
          subject_nid      INTEGER NOT NULL,
          source           INTEGER NOT NULL,
          placement        INTEGER NOT NULL,
          thread_kind      INTEGER NOT NULL,
          thread_root_nid  INTEGER,
          stream_order     BLOB    NOT NULL,
          arrival_commit   INTEGER NOT NULL,
          arrival          INTEGER NOT NULL,
          episode          INTEGER,
          age_known        INTEGER NOT NULL,
          age_ms           INTEGER,
          state            INTEGER NOT NULL,
          presentation     INTEGER,
          summary_gen      INTEGER,
          summary_rev      INTEGER,
          reason           INTEGER,
          CHECK ((thread_kind = 2) = (thread_root_nid IS NOT NULL)),
          CHECK ((age_known = 1) = (age_ms IS NOT NULL)),
          CHECK (episode IS NULL OR arrival = 2),
          CHECK ((state IN (4, 5, 6)) = (presentation IS NOT NULL)),
          CHECK ((state = 6) = (summary_gen IS NOT NULL)),
          CHECK ((summary_gen IS NULL) = (summary_rev IS NULL)),
          CHECK ((state IN (7, 8)) = (reason IS NOT NULL)),
          PRIMARY KEY (room_nid, subject_nid)
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE INDEX notify_candidate_open
          ON notify_candidate (room_nid, thread_kind, thread_root_nid, stream_order)
          WHERE state IN (1, 2, 3, 4, 5, 6)
        """,
        """
        CREATE INDEX notify_candidate_episode
          ON notify_candidate (episode, room_nid, state)
          WHERE episode IS NOT NULL
        """,
        """
        CREATE INDEX notify_candidate_terminal
          ON notify_candidate (arrival_commit)
          WHERE state IN (7, 8)
        """,
        """
        CREATE INDEX notify_candidate_waiting
          ON notify_candidate (source)
          WHERE state IN (1, 2)
        """,
        """
        CREATE TABLE notify_alert (
          alert_key   BLOB    PRIMARY KEY,
          kind        INTEGER NOT NULL,
          room_nid    INTEGER,
          generation  INTEGER NOT NULL,
          state       INTEGER NOT NULL,
          shown_at    INTEGER NOT NULL,
          expires_at  INTEGER,
          CHECK ((kind IN (2, 3)) = (room_nid IS NOT NULL)),
          CHECK ((kind = 1) = (expires_at IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE notify_summary (
          room_nid    INTEGER PRIMARY KEY,
          generation  INTEGER NOT NULL,
          counted     INTEGER NOT NULL,
          highlights  INTEGER NOT NULL,
          more        INTEGER NOT NULL,
          state       INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE notify_episode (
          episode_id       INTEGER PRIMARY KEY AUTOINCREMENT,
          since_digest     BLOB    NOT NULL UNIQUE,
          response         INTEGER NOT NULL,
          individual_used  INTEGER NOT NULL,
          sound            INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE notify_gap_work (
          intent_id        BLOB    PRIMARY KEY,
          room_nid         INTEGER NOT NULL,
          gap_id           INTEGER NOT NULL,
          gap_key          BLOB    NOT NULL,
          priority         INTEGER NOT NULL,
          origin_commit    INTEGER NOT NULL,
          pages_done       INTEGER NOT NULL,
          episode          INTEGER,
          UNIQUE (room_nid, gap_id)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX notify_gap_work_episode ON notify_gap_work (episode) WHERE episode IS NOT NULL",
        """
        CREATE TABLE notify_ring (
          room_nid     INTEGER NOT NULL,
          call_id      TEXT    NOT NULL,
          invite_nid   INTEGER NOT NULL,
          lifetime_ms  INTEGER NOT NULL,
          end_basis    INTEGER NOT NULL,
          ends_at      INTEGER,
          state        INTEGER NOT NULL,
          outcome      INTEGER,
          CHECK ((end_basis = 1) = (ends_at IS NOT NULL)),
          CHECK ((state = 3) = (outcome IS NOT NULL)),
          PRIMARY KEY (room_nid, call_id)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX notify_ring_open ON notify_ring (state) WHERE state IN (1, 2)",
        """
        CREATE TABLE notify_presented (
          identifier      TEXT    PRIMARY KEY,
          lane            INTEGER NOT NULL,
          state           INTEGER NOT NULL,
          decision_seq    INTEGER NOT NULL,
          revision        INTEGER NOT NULL,
          added_revision  INTEGER,
          added_build     BLOB,
          payload         BLOB,
          reason          INTEGER,
          CHECK ((state IN (1, 2)) = (payload IS NOT NULL)),
          CHECK ((added_revision IS NULL) = (added_build IS NULL)),
          CHECK ((state = 5) = (reason IS NOT NULL))
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX notify_presented_pending ON notify_presented (lane, decision_seq) WHERE state = 1",
        "CREATE INDEX notify_presented_terminal ON notify_presented (decision_seq) WHERE state IN (3, 4, 5)",
    ]
    /// The tables version 2 adds: the decision history with the indexes of its newest-first reads and its prune, and
    /// the suppressed rings. A history record names its message and thread root by event ID, never by `event_ref`
    /// integer, so it pins no integer when compaction evicts the message (DC 16 "Interning") and opens the message
    /// after any number of evictions; rooms keep their integers for good, so the record names its room by integer.
    package static let versionTwo: [StaticString] = [
        """
        CREATE TABLE notify_history (
          record_id       INTEGER PRIMARY KEY,
          room_nid        INTEGER NOT NULL,
          event_id        TEXT    NOT NULL UNIQUE,
          thread_kind     INTEGER NOT NULL,
          thread_root_id  TEXT,
          kind            INTEGER NOT NULL,
          origin_ts       INTEGER NOT NULL,
          CHECK ((thread_kind = 2) = (thread_root_id IS NOT NULL))
        ) STRICT
        """,
        "CREATE INDEX notify_history_newest ON notify_history (kind, origin_ts)",
        "CREATE INDEX notify_history_room ON notify_history (kind, room_nid, origin_ts)",
        """
        CREATE TABLE notify_ring_ignored (
          invite_nid  INTEGER PRIMARY KEY,
          room_nid    INTEGER NOT NULL,
          reason      INTEGER NOT NULL
        ) STRICT
        """,
    ]
    /// Version 1 to 2: the two tables, created empty (schema only).
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly),
        // Version 2 to 3: no schema change; a stored payload of version 2 reads the same at version 3.
        MigrationStep(from: .second, statements: [], followUp: .schemaOnly),
        MigrationStep(from: .third, statements: versionFour, followUp: .dataJob(ActivityHistoryMigration.id)),
        MigrationStep(from: .fourth, statements: versionFive, followUp: .schemaOnly),
        MigrationStep(from: .fifth, statements: versionSix, followUp: .schemaOnly),
        MigrationStep(from: .sixth, statements: versionSeven, followUp: .schemaOnly),
        MigrationStep(from: .seventh, statements: versionEight, followUp: .schemaOnly),
    ]

    /// Private reply state links to the normal outbox without duplicating the message or its content.
    private static let versionEight: [StaticString] = [
        """
        CREATE TABLE activity_reply (
          occurrence_id TEXT NOT NULL REFERENCES activity_occurrence (occurrence_id) ON DELETE CASCADE,
          txn_id TEXT NOT NULL,
          room_nid INTEGER NOT NULL,
          delivery INTEGER NOT NULL DEFAULT 0 CHECK (delivery BETWEEN 0 AND 2),
          PRIMARY KEY (occurrence_id, txn_id)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX activity_reply_pending ON activity_reply (room_nid, txn_id) WHERE delivery < 2",
    ]
}

/// The identifier of PN's module, beside FabricStore's `core` and DC's modules.
extension SchemaModuleID {
    /// PN's notification ledger (PN 1.7.1).
    package static let notify = SchemaModuleID("notify")
}

/// SQL owned by `NotifyModule`.
package protocol NotifyStatement: ModuleStatement where Owner == NotifyModule {}
