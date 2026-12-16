package import FabricStore

/// The account store's schema module `work` (backbone 4.2, DC 5.1): intents, their dependencies, the import
/// tombstones, the withdrawal markers (agent access 7.3), observation watches and deferred-job marks.
///
/// `AccountRuntime` registers it with the other account-store modules (backbone 10.3). The partial unique
/// index `intent_live_key` makes the idempotency key unique only among rows that are not `failed` (5) or
/// `cancelled` (6), so a terminal row kept for display never blocks its successor (attack R3-INTEGRITY-06).
package enum WorkModule: SchemaModule {
    /// `work`.
    package static let id = SchemaModuleID("work")
    /// Version 2: version 1 plus `withdrawn_command` and `agent_command` (agent access 6.3, 7.3, CR-W12-50, CR-W12-93).
    /// Version 3: plus `intent_transmission`, whether a request of an intent with frozen bytes may have left this Mac
    /// (`IntentTransmission`). The account store is owner-migrated: the role that owns the account runs the step once,
    /// and a build that knows only version 2 opens the store read only, so no older writer resends an intent whose row
    /// says nothing left. An intent frozen before the step has no row, which reads "may have left": its cancel stays
    /// refused as before.
    /// Version 4: plus `intent_bound`, the wall-clock instant from which an intent's connectivity bound runs
    /// (`IntentBound`, DESIGN 3.12.3): a send still waiting for a connection an hour after it was sent is held for the
    /// person. Owner-migrated as version 3; an intent created before the step has no row, and the engine starts its
    /// bound the first time it looks.
    /// Version 5: `intent_bound` keeps the wait itself on the machine's continuous clock (`IntentBoundMark`): the wait
    /// accumulated at its mark, the boot session, the continuous clock's time since boot and the wall clock then, since
    /// an instant on a clock that a skewed homeserver or a clock set by hand can move judged an act an hour old in its
    /// first second. Owner-migrated as version 3; a version 4 row keeps its `since_ms` with the new columns `NULL`, and
    /// the engine's first look gives it a wait once, short of the bound (`IntentBoundMark.upgradeMargin`).
    package static let currentVersion = SchemaVersion.fifth
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1; rows a build cannot interpret are protected by `payload_version`, not by
    /// a writer floor (backbone 4.2).
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of backbone 4.2 and DC 5.1.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE intent (
          intent_id        BLOB    PRIMARY KEY,
          kind             TEXT    NOT NULL,
          idempotency_key  BLOB    NOT NULL,
          lane             TEXT,
          lane_seq         INTEGER,
          state            INTEGER NOT NULL,
          step             TEXT    NOT NULL,
          payload_version  INTEGER NOT NULL,
          payload          BLOB    NOT NULL,
          attempts         INTEGER NOT NULL,
          last_failure     TEXT,
          park_reason      TEXT,
          terminal_reason  TEXT,
          created_commit   INTEGER NOT NULL,
          trace            BLOB    NOT NULL,
          CHECK ((state = 3) = (park_reason IS NOT NULL)),
          CHECK ((state = 5) = (terminal_reason IS NOT NULL)),
          CHECK ((lane IS NULL) = (lane_seq IS NULL))
        ) STRICT
        """,
        """
        CREATE TABLE intent_dependency (
          intent_id   BLOB    NOT NULL,
          depends_on  BLOB    NOT NULL,
          kind        INTEGER NOT NULL,
          PRIMARY KEY (intent_id, depends_on)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX intent_runnable ON intent (state, lane, lane_seq)",
        "CREATE UNIQUE INDEX intent_live_key ON intent (idempotency_key) WHERE state NOT IN (5, 6)",
        "CREATE INDEX intent_lane_order ON intent (lane, lane_seq)",
        "CREATE INDEX intent_dependency_target ON intent_dependency (depends_on)",
        """
        CREATE TABLE imported_command (
          command_id      BLOB    PRIMARY KEY,
          imported_commit INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE intent_watch (
          intent_id  BLOB NOT NULL,
          scope      TEXT NOT NULL,
          kind       TEXT NOT NULL,
          PRIMARY KEY (intent_id, scope, kind)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX intent_watch_scope ON intent_watch (scope, kind)",
        """
        CREATE TABLE job_mark (
          job       TEXT    NOT NULL,
          item      BLOB    NOT NULL,
          priority  INTEGER NOT NULL,
          PRIMARY KEY (job, item)
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX job_mark_order ON job_mark (job, priority, item)",
    ] + versionTwo + versionThree + versionFour + versionFive
    /// Version 1 to 2: the withdrawal markers' and the agent commands' tables, created empty; 2 to 3: the transmission
    /// markers' table, created empty (every intent frozen before it reads "may have left"); 3 to 4: the bounds' table,
    /// created empty; 4 to 5: the bounds' wait columns, `NULL` in the rows that exist.
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly),
        MigrationStep(from: .second, statements: versionThree, followUp: .schemaOnly),
        MigrationStep(from: .third, statements: versionFour, followUp: .schemaOnly),
        MigrationStep(from: .fourth, statements: versionFive, followUp: .schemaOnly),
    ]

    /// What version 2 adds (agent access 6.3, 7.3): `withdrawn_command`, the commands `work.withdrawCommand` dropped
    /// unimported, and `agent_command`, the sealed payloads of the imported agent-access commands their status is read
    /// from once their intents are gone, with their origins and how each deleted intent had ended (`AgentCommands`). A `[StaticString]` list, like every module's DDL, so the
    /// statement-plan check's source scan finds it.
    private static let versionTwo: [StaticString] = [
        """
        CREATE TABLE withdrawn_command (
          command_id        BLOB    PRIMARY KEY,
          withdrawn_commit  INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE agent_command (
          command_id       BLOB    PRIMARY KEY,
          kind             TEXT    NOT NULL,
          payload          BLOB    NOT NULL,      -- the command's payload, sealed under the command ID
          origin           BLOB    NOT NULL,      -- the command's origin (CommandOrigin), sealed under the command ID
          imported_commit  INTEGER NOT NULL,
          ending           TEXT,                  -- how its intent ended when the engine deleted it (IntentEnd), else NULL
          final_state      BLOB,                  -- a deleted success's last intent state, sealed under the command ID
          CHECK (final_state IS NULL OR ending = '["succeeded"]')
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// What version 3 adds: `intent_transmission`, one row per intent whose bytes are frozen and of which no request is
    /// known to have left this Mac yet (`IntentTransmission`): `state` 1 while a started request has not ended, 0 while
    /// no request started or every one that did ended before any byte of it was written. An intent with no row may have
    /// reached the server.
    private static let versionThree: [StaticString] = [
        """
        CREATE TABLE intent_transmission (
          intent_id  BLOB    PRIMARY KEY,
          state      INTEGER NOT NULL CHECK (state IN (0, 1))
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// What version 4 adds: `intent_bound`, one row per live intent of a kind with a connectivity bound
    /// (`IntentBehaviour.connectivityBound`): `since_ms`, this Mac's wall clock in Unix milliseconds when the intent was
    /// created or the person last chose Send Now, from which the bound runs.
    private static let versionFour: [StaticString] = [
        """
        CREATE TABLE intent_bound (
          intent_id  BLOB    PRIMARY KEY,
          since_ms   INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
    ]

    /// What version 5 adds to `intent_bound` (`IntentBoundMark`): `waited_ms`, the wait accumulated at the mark; `boot`,
    /// the boot session (`kern.bootsessionuuid`) of `mono_ms`, the machine's continuous clock since boot at the mark;
    /// `read_ms`, this Mac's wall clock at the mark. `since_ms` stays the wall clock at the act.
    private static let versionFive: [StaticString] = [
        "ALTER TABLE intent_bound ADD COLUMN waited_ms INTEGER",
        "ALTER TABLE intent_bound ADD COLUMN boot BLOB",
        "ALTER TABLE intent_bound ADD COLUMN mono_ms INTEGER",
        "ALTER TABLE intent_bound ADD COLUMN read_ms INTEGER",
    ]

    /// The sealed `intent.payload` column; the row key is the intent ID.
    static let payloadColumn = SealedColumn(module: id, table: "intent", column: "payload")
}

/// SQL owned by `WorkModule`.
package protocol WorkStatement: ModuleStatement where Owner == WorkModule {}
