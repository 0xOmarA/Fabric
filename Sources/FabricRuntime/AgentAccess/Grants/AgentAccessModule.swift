internal import FabricAccount
package import FabricStore

/// Agent access's schema module of `registry.sqlite` (agent access 4.3, 11; CR-W12-51): the module generation, the
/// clients the user decided on, the sealed grants, and the control rows (step answers, `clear_activity_before`,
/// `forget_all`) with their MACs. Written only by the app (`AccessGrantWriter`), read by both roles.
///
/// The registry is power-safe, so an approval and a revocation survive power loss. Every write to the module bumps the
/// generation by compare-and-set, so two app windows that race leave one write in effect and every request of the
/// agent re-reads one indexed row to learn whether anything changed. A grant's body is sealed under its account's
/// sealing key with its client, account and generation bound; a control row is acted on only when its MACs verify.
/// Like the rest of the registry the module evolves additively (backbone 3.8): a later build may add a decision or
/// control code, which this build reads as unrecognised.
package enum AgentAccessModule: SchemaModule {
    /// `agent_access`.
    package static let id = SchemaModuleID.agentAccess
    /// Version 3: version 2's tables, with grant bodies whose options hold the six ask choices (`GrantOptions`' second
    /// form). The step changes no table: a body of the first form, which a version 2 file holds, opens with every ask on,
    /// and the next write of the grant seals the second form, which an older build cannot open (it ignores that grant).
    package static let currentVersion = SchemaVersion.third
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of 4.3.
    package static let creation: [StaticString] = versionOne + versionTwo
    /// Version 1 to 2: `access_control.client_key`, the client a `forget_client` request (kind 4, Remove…) names.
    /// Version 2 to 3: no table changes; it marks a file whose grant bodies may hold the second form of the options.
    package static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly), MigrationStep(from: .second, statements: [], followUp: .schemaOnly),
    ]

    /// What version 2 adds: the column of the client a `forget_client` request names (kind 4), absent for every other
    /// kind. It is a `[StaticString]` list literal so lint L11 and the statement-plan scan read it as creation DDL.
    package static let versionTwo: [StaticString] = [
        "ALTER TABLE access_control ADD COLUMN client_key BLOB",
    ]

    /// What version 1 created.
    package static let versionOne: [StaticString] = [
        """
        CREATE TABLE access_module (
          singleton   INTEGER PRIMARY KEY CHECK (singleton = 1),
          generation  INTEGER NOT NULL           -- bumped by every write of a client, a grant or a control request
        ) STRICT
        """,
        """
        CREATE TABLE access_client (
          client_key    BLOB    PRIMARY KEY,     -- ClientKey computed by the app from the code
          code          TEXT    NOT NULL,        -- ClientCode, canonical JSON
          host_kind     TEXT    NOT NULL,        -- ClientHostKind
          display_name  TEXT    NOT NULL,        -- copied from the request row whose MAC verified
          icon_path     TEXT,                    -- copied likewise; absent for the generic icon
          state         INTEGER NOT NULL,        -- ClientDecision
          generation    INTEGER NOT NULL,        -- module generation of the decision
          CHECK (length(client_key) = 16)
        ) STRICT
        """,
        """
        CREATE TABLE access_grant (
          client_key   BLOB    NOT NULL,         -- ClientKey, 16 bytes
          account_key  BLOB    NOT NULL,         -- AccountKey text bytes
          generation   INTEGER NOT NULL,         -- bound into the body's associated data
          body         BLOB    NOT NULL,         -- sealed GrantBody, agent_access|access_grant|body|<client><account><generation>
          PRIMARY KEY (client_key, account_key),
          CHECK (length(client_key) = 16)
        ) STRICT
        """,
        """
        CREATE TABLE access_control (
          request_id   BLOB    PRIMARY KEY,      -- 16 random bytes
          kind         INTEGER NOT NULL,         -- ControlKindCode: 1 step answer, 2 clear_activity_before, 3 forget_all, 4 forget_client
          generation   INTEGER NOT NULL,         -- the module generation the request names
          step_id      BLOB,                     -- the answered step (kind 1)
          answer       INTEGER,                  -- 1 allowed, 2 refused (kind 1)
          agent_file   BLOB,                     -- agent.sqlite's file id the request names (kinds 2, 3 and 4)
          before_seq   INTEGER,                  -- clear the activity rows below this seq (kind 2)
          CHECK (length(request_id) = 16),
          CHECK ((kind = 1) = (step_id IS NOT NULL AND answer IS NOT NULL)),
          CHECK ((kind = 1) = (agent_file IS NULL)),
          CHECK ((kind = 2) = (before_seq IS NOT NULL))
        ) STRICT
        """,
        """
        CREATE TABLE access_control_mac (
          request_id   BLOB    NOT NULL,         -- the control row
          account_key  BLOB    NOT NULL,         -- one MAC per account the request covers
          mac          BLOB    NOT NULL,         -- HMAC-SHA256 under the account's control key
          PRIMARY KEY (request_id, account_key)
        ) STRICT
        """,
        "CREATE INDEX access_control_step ON access_control (step_id) WHERE kind = 1",
    ]
}

/// The module's identifier, declared with the module.
extension SchemaModuleID {
    /// Agent access's tables of `registry.sqlite` (agent access 4.3).
    package static let agentAccess = SchemaModuleID("agent_access")
}

/// The registry's module set with agent access's module, declared with the module.
extension SchemaModuleSet {
    /// The modules of `registry.sqlite` agent access's readers and writer open: FabricAccount's registry and stored
    /// locks, PN's `device_preference` (whose agent access preference turns every grant off) and `agent_access`.
    package static var registryWithAgentAccess: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([RegistryModule.self, AccountLockModule.self, DevicePreferenceModule.self, AgentAccessModule.self])
        }
    }
}

/// SQL owned by `AgentAccessModule`.
package protocol AgentAccessStatement: ModuleStatement where Owner == AgentAccessModule {}
