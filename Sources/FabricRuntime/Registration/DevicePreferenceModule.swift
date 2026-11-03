internal import FabricAccount
package import FabricStore

/// PN's schema module of `registry.sqlite` (PN 1.2.3): the background-delivery preference of this Mac, the agent access
/// preference (agent access 2.3) and the registration stamp, the copy of Fabric the app intends to run as the agent.
///
/// The registry is power-safe and multi-writer, so the preference lives here and never in `ui.sqlite`: a damaged
/// UI database can never turn background syncing back on against the user's choice (attack R1-IC-15). Every table holds
/// at most one row (`singleton = 1`). An absent preference row is the default `on` (for both preferences); an absent stamp row means no
/// app has registered an agent from this root yet. Like the rest of the registry the module evolves additively
/// (backbone 3.8): a later build may add a preference code, which this build reads as unrecognised.
package enum DevicePreferenceModule: SchemaModule {
    /// `device_preference`.
    package static let id = SchemaModuleID.devicePreference
    /// Version 2: version 1 plus `agent_access_preference` (agent access 2.3, CR-W12-52).
    package static let currentVersion = SchemaVersion.second
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The preference and the stamp of PN 1.2.3, and the agent access preference.
    package static let creation: [StaticString] = versionOne + versionTwo
    /// Version 1 to 2: the agent access preference's table, created empty (its absent row is the default `on`).
    package static let steps: [MigrationStep] = [MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly)]

    /// What version 1 created: the preference and the stamp of PN 1.2.3 (a registry created before agent access holds
    /// these alone).
    package static let versionOne: [StaticString] = [
        """
        CREATE TABLE device_preference (
          singleton            INTEGER PRIMARY KEY CHECK (singleton = 1),
          background_delivery  INTEGER NOT NULL      -- BackgroundDeliveryPreference code
        ) STRICT
        """,
        """
        CREATE TABLE agent_registration (
          singleton  INTEGER PRIMARY KEY CHECK (singleton = 1),
          build_id   BLOB    NOT NULL,               -- FabricBuildID of the copy that registered
          app_path   TEXT    NOT NULL                -- its bundle path, symlinks resolved
        ) STRICT
        """,
    ]
    /// What version 2 adds: `agent_access_preference`. A `[StaticString]` list, like every module's DDL, so the
    /// statement-plan check's source scan finds it.
    private static let versionTwo: [StaticString] = [
        """
        CREATE TABLE agent_access_preference (
          singleton     INTEGER PRIMARY KEY CHECK (singleton = 1),
          agent_access  INTEGER NOT NULL             -- AgentAccessPreference code
        ) STRICT
        """,
    ]
}

/// The module's identifier, declared with the module.
extension SchemaModuleID {
    /// PN's tables of `registry.sqlite` (PN 1.2.3).
    package static let devicePreference = SchemaModuleID("device_preference")
}

/// The registry's module set with PN's module, declared with the module.
extension SchemaModuleSet {
    /// The modules of `registry.sqlite` a role's composition root opens: FabricAccount's registry and stored locks,
    /// and PN's `device_preference`.
    package static var registryWithDevicePreference: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([RegistryModule.self, AccountLockModule.self, DevicePreferenceModule.self])
        }
    }
}
