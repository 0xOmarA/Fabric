package import FabricStore

/// PN's schema module of `agent.sqlite` (PN 1.10.2, 1.8.7; backbone 3.1): the agent singleton's status row, the
/// file's identity, one row per account with ownership, health, yield liveness and the crash-loop count, the
/// health notices it showed, the activation requests of its relay, and agent access's operation index
/// (`access_operation`, agent access 4.3, 6.3).
///
/// The file is crash-safe with `CorruptionPolicy.recreate` (backbone 2.4): nothing in it is primary data, so a
/// damaged file is renamed aside and rewritten from the agent's live state, and a power cut that moves it
/// backwards loses nothing a notification depends on. Like every non-fenced database it evolves additively
/// (backbone 3.8): a later build adds tables and codes; readers decode an unknown code as unrecognised, never as
/// corruption.
package enum AgentModule: SchemaModule {
    /// `agent`.
    package static let id = SchemaModuleID.agentStatus
    /// Version 2: version 1 with agent access's operation index (`access_operation`, CR-W12-105).
    package static let currentVersion = SchemaVersion.second
    /// Every build reads version 2: an older build never queries the new table.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 2: an older build writes no operation (agent access does not run in it).
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of PN 1.10.2 and 1.8.7, and agent access's operation index.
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
    ] + versionTwo
    /// Version 1 to 2: the operation index, created empty (schema only).
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly)
    ]

    /// What version 2 adds: `access_operation` (agent access 4.3, 6.3), an index that names the tool and account of each
    /// operation the agent started, newest 4,096 kept. Ownership is not here: it comes from the command's origin in the
    /// inbox, the import tombstone or the intent, so a recreated file loses only this index, which `get_operation` then
    /// rebuilds from the origin. It is a `[StaticString]` list literal so lint L11 and the statement-plan scan read it as
    /// creation DDL.
    private static let versionTwo: [StaticString] = [
        """
        CREATE TABLE access_operation (
          operation_id  BLOB    PRIMARY KEY,    -- CommandID, 16 bytes
          account_key   BLOB    NOT NULL,       -- AccountKey text bytes
          tool          TEXT    NOT NULL,       -- the tool's wire name
          CHECK (length(operation_id) = 16)
        ) STRICT
        """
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
