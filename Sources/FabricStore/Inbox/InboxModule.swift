/// The command inbox's schema (backbone 4.2), owned by FabricStore.
///
/// The inbox never refuses an older writer (backbone 3.8, attack R2-INTEGRITY-08): its `min_writer_build`
/// is pinned at `anyBuild` (a stamp test fails any build that raises it), every later column must carry a
/// default meaning "written by an older build", and every row records its kind and payload version, so a
/// notification reply typed into an old agent process is always committed.
package enum InboxModule: SchemaModule {
    /// `inbox`.
    package static let id = SchemaModuleID.inbox
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads the inbox.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Pinned: every build writes the inbox.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The `command` table of backbone 4.2.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE command (
          seq              INTEGER PRIMARY KEY,
          command_id       BLOB    NOT NULL UNIQUE,
          kind             TEXT    NOT NULL,
          payload_version  INTEGER NOT NULL,
          lane             TEXT,
          payload          BLOB    NOT NULL,
          origin           TEXT    NOT NULL,
          trace            BLOB    NOT NULL
        ) STRICT
        """
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []

    /// The sealed `command.payload` column.
    static let payloadColumn = SealedColumn(module: .inbox, table: "command", column: "payload")
}

extension SchemaModuleSet {
    /// The inbox modules of this build.
    package static var inbox: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([InboxModule.self])
        }
    }
}
