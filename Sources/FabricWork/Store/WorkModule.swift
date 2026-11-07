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
    package static let currentVersion = SchemaVersion.second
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
    ] + versionTwo
    /// Version 1 to 2: the withdrawal markers' and the agent commands' tables, created empty.
    package static let steps: [MigrationStep] = [MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly)]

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

    /// The sealed `intent.payload` column; the row key is the intent ID.
    static let payloadColumn = SealedColumn(module: id, table: "intent", column: "payload")
}
