package import FabricStore

/// PN's schema module of `agent.sqlite` (PN 1.10.2, 1.8.7; backbone 3.1): the agent singleton's status row, the
/// file's identity, one row per account with ownership, health, yield liveness and the crash-loop count, the
/// health notices it showed, the activation requests of its relay, and agent access's operation index
/// (`access_operation`, agent access 4.3, 6.3), Fabric-side steps (`access_step`, 4.3, 4.7), requests, daily quotas,
/// activity log and applied control requests (`access_request`, `access_quota`, `access_activity`,
/// `access_control_applied`, 4.3, 11, 12.1), and the catalog summary the running agent publishes (`access_catalog`,
/// `access_catalog_tool`, 4.3).
///
/// The file is crash-safe with `CorruptionPolicy.recreate` (backbone 2.4): nothing in it is primary data, so a
/// damaged file is renamed aside and rewritten from the agent's live state, and a power cut that moves it
/// backwards loses nothing a notification depends on. Like every non-fenced database it evolves additively
/// (backbone 3.8): a later build adds tables and codes; readers decode an unknown code as unrecognised, never as
/// corruption.
package enum AgentModule: SchemaModule {
    /// `agent`.
    package static let id = SchemaModuleID.agentStatus
    /// Version 6: version 5 with the display copy of each Fabric-side step the app's ask card reads.
    package static let currentVersion = SchemaVersion.sixth
    /// Every build reads version 6: an older build never queries the new tables.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 6: an older build writes no operation, step, request, quota, activity, catalog or step
    /// display row (agent access does not run in it), and an older agent's step has no display, which the card says.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of PN 1.10.2 and 1.8.7, and agent access's operation index and steps.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE agent_status (
          id             INTEGER PRIMARY KEY CHECK (id = 1),
          build_id       BLOB    NOT NULL,      -- running FabricBuildID
          disk_build_id  BLOB    NOT NULL,      -- FabricBuildID found on disk at the last check
          pid            INTEGER NOT NULL,
          instance_id    BLOB    NOT NULL,      -- 16 random bytes per process start
          phase          INTEGER NOT NULL,      -- AgentPhaseCode, dormant reason included
          authorization  INTEGER NOT NULL       -- PresenterAuthorization the agent last read
        ) STRICT
        """,
        """
        CREATE TABLE agent_file (
          id       INTEGER PRIMARY KEY CHECK (id = 1),
          file_id  BLOB    NOT NULL             -- 16 random bytes written when this file is created (or recreated)
        ) STRICT
        """,
        """
        CREATE TABLE agent_account (
          account_key            BLOB    PRIMARY KEY,
          ownership              INTEGER NOT NULL,           -- OwnershipCode
          health                 INTEGER NOT NULL,           -- 1 healthy, 2 degraded
          problem                TEXT,                       -- DeliveryProblem code
          yield_liveness         INTEGER NOT NULL DEFAULT 0, -- bumped at most once per second while finishing a response
          catch_up_position      BLOB,                       -- SyncPositionDigest of the last ownership without a final segment
          catch_up_build         BLOB,                       -- FabricBuildID of that ownership
          catch_up_starts        INTEGER NOT NULL DEFAULT 0, -- consecutive such ownerships at that position and build
          CHECK ((health = 2) = (problem IS NOT NULL)),
          CHECK ((catch_up_starts = 0) = (catch_up_position IS NULL)),
          CHECK ((catch_up_position IS NULL) = (catch_up_build IS NULL))
        ) STRICT
        """,
        """
        CREATE TABLE health_notice (
          identifier   TEXT    PRIMARY KEY,     -- fab1.h.agent or fab1.h.<AccountKey>
          scope        INTEGER NOT NULL,        -- 1 agent, 2 account
          account_key  BLOB,
          problem      TEXT    NOT NULL,
          shown        INTEGER NOT NULL,        -- 1 shown, 2 withdrawn
          CHECK ((scope = 2) = (account_key IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE activation_request (
          seq  INTEGER PRIMARY KEY,
          url  TEXT    NOT NULL                 -- ActivationURL (store nids only); deleted 30 s after insertion
        ) STRICT
        """,
    ] + versionTwo + versionThree + versionFour + versionFive + versionSix
    /// Version 1 to 2: the operation index; 2 to 3: the steps; 3 to 4: requests, quotas, activity and applied
    /// controls; 4 to 5: the catalog summary; 5 to 6: the step displays; each created empty (schema only).
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly),
        MigrationStep(from: .second, statements: versionThree, followUp: .schemaOnly),
        MigrationStep(from: .third, statements: versionFour, followUp: .schemaOnly),
        MigrationStep(from: .fourth, statements: versionFive, followUp: .schemaOnly),
        MigrationStep(from: .fifth, statements: versionSix, followUp: .schemaOnly),
    ]

    /// What version 6 adds: `access_step_display` (agent access 4.7), one row per step the agent stored, holding what the
    /// app's ask card shows (`StepDisplay`) sealed under the account's sealing key for the step's id. Deleted with its
    /// step's row. A `[StaticString]` list literal so lint L11 and the statement-plan scan read it as creation DDL.
    package static let versionSix: [StaticString] = [
        """
        CREATE TABLE access_step_display (
          step_id  BLOB  PRIMARY KEY,           -- StepID of an access_step row, 16 bytes
          display  BLOB  NOT NULL,              -- sealed StepDisplay, agent|access_step_display|display|<step id hex>
          CHECK (length(step_id) = 16)
        ) STRICT
        """
    ]

    /// What version 2 adds: `access_operation` (agent access 4.3, 6.3), an index that names the tool and account of each
    /// operation the agent started, newest 4,096 kept. Ownership is not here: it comes from the command's origin in the
    /// inbox, the import tombstone or the intent, so a recreated file loses only this index, which `get_operation` then
    /// rebuilds from the origin. It is a `[StaticString]` list literal so lint L11 and the statement-plan scan read it as
    /// creation DDL.
    package static let versionTwo: [StaticString] = [
        """
        CREATE TABLE access_operation (
          operation_id  BLOB    PRIMARY KEY,    -- CommandID, 16 bytes
          account_key   BLOB    NOT NULL,       -- AccountKey text bytes
          tool          TEXT    NOT NULL,       -- the tool's wire name
          CHECK (length(operation_id) = 16)
        ) STRICT
        """
    ]

    /// What version 3 adds: `access_step` (agent access 4.3, 4.7), one row per Fabric-side step: who made it, for which
    /// tool and arguments (so a repeated call joins a pending step), the command identity derived from it (so
    /// `get_operation` finds a step before anything is submitted), its state, the sealed `{step, prepared command,
    /// activation token hash}` and its expiry on the homeserver's clock (`ServerInstant` milliseconds, BB Law 14: no local
    /// instant is persisted). Closed rows beyond the newest 1,024 are trimmed. A `[StaticString]` list literal, so lint
    /// L11 and the statement-plan scan read it as creation DDL.
    package static let versionThree: [StaticString] = [
        """
        CREATE TABLE access_step (
          step_id      BLOB    PRIMARY KEY,    -- StepID, 16 bytes
          client_key   BLOB    NOT NULL,       -- ClientKey, 16 bytes
          account_key  BLOB    NOT NULL,       -- AccountKey text bytes
          kind         TEXT    NOT NULL,       -- StepKindName
          tool         TEXT    NOT NULL,       -- the tool's wire name
          arguments    BLOB    NOT NULL,       -- ArgumentDigest of the call, 32 bytes
          command_id   BLOB    NOT NULL UNIQUE, -- CommandID derived from the step id, 16 bytes
          state        INTEGER NOT NULL,       -- StepState
          body         BLOB    NOT NULL,       -- sealed StepBody, associated data agent|access_step|body|<step><client><account><kind>
          expires_at   INTEGER NOT NULL,       -- ServerInstant milliseconds on the account's homeserver clock
          CHECK (length(step_id) = 16),
          CHECK (length(client_key) = 16),
          CHECK (length(arguments) = 32),
          CHECK (length(command_id) = 16),
          CHECK (state BETWEEN 1 AND 6)
        ) STRICT
        """,
        "CREATE INDEX access_step_open ON access_step (client_key, account_key, tool, arguments) WHERE state IN (1, 2)",
    ]

    /// What version 4 adds (agent access 4.3, 11, 12.1, CR-W12-51): the request rows with one MAC per registered account
    /// (at most 64, the least recently seen evicted first; "seen" is an order, not a time, Law 14), the daily quotas
    /// keyed by the day of the account's homeserver clock, the activity log (an aggregated row carries its aggregation
    /// key, whose conversation part is a keyed digest, so no unsealed column names whom the user talks to; the sealed
    /// detail holds the targets), each account's count of inserted activity rows (its bounds are checked at every 256th
    /// of its own inserts, whatever other accounts write), and the ids of control requests already applied. A `[StaticString]` list literal, so
    /// lint L11 and the statement-plan scan read it as creation DDL.
    package static let versionFour: [StaticString] = [
        """
        CREATE TABLE access_request (
          client_key     BLOB    PRIMARY KEY,   -- ClientKey of the measured code, 16 bytes
          code           TEXT    NOT NULL,      -- ClientCode, canonical JSON
          host_kind      TEXT    NOT NULL,      -- ClientHostKind
          display_name   TEXT    NOT NULL,      -- the display name of 3.5
          team_name      TEXT,                  -- the signer's team name, when measured
          icon_path      TEXT,                  -- the bundle's icon file
          declared_name  TEXT,                  -- clientInfo.name as declared, display only
          request_code   TEXT    NOT NULL,      -- K7Q-42F
          activation     BLOB    NOT NULL,      -- SHA-256 of the newest notice's activation token, 32 bytes
          seen_order     INTEGER NOT NULL,      -- bumped when last-seen is refreshed; eviction order
          CHECK (length(client_key) = 16),
          CHECK (length(activation) = 32)
        ) STRICT
        """,
        """
        CREATE TABLE access_request_mac (
          client_key   BLOB    NOT NULL,        -- the request row
          account_key  BLOB    NOT NULL,        -- one MAC per registered account
          mac          BLOB    NOT NULL,        -- HMAC-SHA256 under the account's request key
          PRIMARY KEY (client_key, account_key)
        ) STRICT
        """,
        """
        CREATE TABLE access_quota (
          client_key   BLOB    NOT NULL,
          account_key  BLOB    NOT NULL,
          class        TEXT    NOT NULL,        -- AccessRateClass with a daily quota, or upload_bytes
          day          INTEGER NOT NULL,        -- ServerInstant milliseconds / 86,400,000 on the account's homeserver clock
          used         INTEGER NOT NULL,
          PRIMARY KEY (client_key, account_key, class)
        ) STRICT
        """,
        """
        CREATE TABLE access_activity (
          seq          INTEGER PRIMARY KEY,
          at           INTEGER,                 -- ServerInstant milliseconds on the account's homeserver clock, when known
          hour_bucket  INTEGER,                 -- at / 3,600,000
          client_key   BLOB,                    -- absent only for the history_reset row
          account_key  BLOB,                    -- absent for account-less rows
          tool         TEXT,                    -- the catalog's tool name, or push
          outcome      TEXT    NOT NULL,        -- succeeded, pending, failed:<code>, refused:<code>, approval:<event>, history_reset
          operation    BLOB,                    -- CommandID of a command tool's call
          count        INTEGER NOT NULL DEFAULT 1,
          aggregate    TEXT    UNIQUE,          -- the aggregation key of a counted row
          detail       BLOB                     -- sealed targets, agent|access_activity|detail|<seq>
        ) STRICT
        """,
        "CREATE INDEX access_activity_account ON access_activity (account_key, seq)",
        """
        CREATE TABLE access_activity_inserts (
          account_key  BLOB    PRIMARY KEY,     -- one account's rows
          inserts      INTEGER NOT NULL         -- rows inserted for it; its bounds are checked at every 256th
        ) STRICT
        """,
        """
        CREATE TABLE access_control_applied (
          request_id  BLOB    PRIMARY KEY       -- access_control.request_id, recorded in the transaction that applies it
        ) STRICT
        """,
    ]
}

extension AgentModule {
    /// What version 5 adds (agent access 4.3, CR-W12-109): the catalog summary the running agent publishes at every
    /// start in one transaction, one header row (the catalog's digest and the publishing build) and one row per tool
    /// (name, title, action classes, whether it takes files, whether it is a command tool, its listing position). It
    /// grants nothing and needs no MAC. A `[StaticString]` list literal, so lint L11 and the statement-plan scan read it
    /// as creation DDL.
    package static let versionFive: [StaticString] = [
        """
        CREATE TABLE access_catalog (
          id        INTEGER PRIMARY KEY CHECK (id = 1),
          digest    BLOB    NOT NULL,             -- SHA-256 of the catalog's descriptors, 32 bytes
          build_id  BLOB    NOT NULL,             -- FabricBuildID of the agent that published it
          CHECK (length(digest) = 32)
        ) STRICT
        """,
        """
        CREATE TABLE access_catalog_tool (
          position  INTEGER PRIMARY KEY,          -- the tool's place in the catalog's listing order
          name      TEXT    NOT NULL UNIQUE,      -- the tool's wire name
          title     TEXT    NOT NULL,             -- the title the activity pane shows
          classes   TEXT    NOT NULL,             -- ActionClass names, comma-separated, in ActionClass order
          files     INTEGER NOT NULL,             -- 1 takes files, 2 none
          kind      INTEGER NOT NULL,             -- CatalogToolKind: 1 command, 2 query
          CHECK (files IN (1, 2)),
          CHECK (kind IN (1, 2))
        ) STRICT
        """,
    ]
}

/// The agent module's identifier, declared with the module.
extension SchemaModuleID {
    /// PN's tables of `agent.sqlite` (PN 1.10.2).
    package static let agentStatus = SchemaModuleID("agent")
}

/// The agent database's module set, declared with the module.
extension SchemaModuleSet {
    /// The modules of `agent.sqlite`.
    package static var agentStatus: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([AgentModule.self])
        }
    }
}

/// SQL owned by `AgentModule`.
package protocol AgentStatement: ModuleStatement where Owner == AgentModule {}
