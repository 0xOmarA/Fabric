package import FabricStore

/// ES's account-store schema module `edge` (ES 1.2.5, 6.3): what Fabric knows about the account's homeserver.
///
/// `server_facts` holds at most one row (`singleton = 1`): the persisted `ServerFacts` document, in which every fact
/// keeps its knowledge state, so a restart tells "never fetched" from "fetched, absent" (STARTUP-10). An absent row
/// means no refresh has recorded anything yet. Any process reads the row; only the owner's `ServerFactsLoop` writes it,
/// in one fenced transaction per refresh that changed something.
///
/// `AccountRuntime` registers it after the other account-store modules (backbone 10.3).
package enum EdgeModule: SchemaModule {
    /// `edge`.
    package static let id = SchemaModuleID.edge
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The facts table of ES 1.2.5.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE server_facts (
          singleton  INTEGER PRIMARY KEY CHECK (singleton = 1),
          document   BLOB    NOT NULL                -- ServerFacts as JSON (ServerFactsJSON)
        ) STRICT
        """
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The module identifier of ES's server facts.
extension SchemaModuleID {
    /// ES's server facts (backbone 3.2's module list).
    package static let edge = SchemaModuleID("edge")
}
