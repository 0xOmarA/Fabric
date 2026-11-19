/// The command inbox's schema (backbone 4.2), owned by FabricStore.
///
/// The inbox never refuses an older writer (backbone 3.8, attack R2-INTEGRITY-08): its `min_writer_build`
/// is pinned at `anyBuild` (a stamp test fails any build that raises it), every later column must carry a
/// default meaning "written by an older build", and every row records its kind and payload version, so a
/// notification reply typed into an old agent process is always committed.
package enum InboxModule: SchemaModule {
    /// `inbox`.
    package static let id = SchemaModuleID.inbox
    /// Version 2: every row carries when and by which build it was written (`InboxStamp`, U-A-1), `NULL` in a row an
    /// older build writes, which the importer holds for the person instead of sending (it may be days old).
    package static let currentVersion = SchemaVersion.second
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
    ] + versionTwo
    /// Version 1 to 2: the stamp's columns, `NULL` in the rows that exist (an older build wrote them).
    package static let steps: [MigrationStep] = [MigrationStep(from: .first, statements: versionTwo, followUp: .schemaOnly)]

    /// What version 2 adds to `command`, each column defaulting to `NULL`, "an older build wrote it" (an older build keeps
    /// writing the inbox, and leaves them so): `written_at`, this Mac's wall clock in Unix milliseconds; `written_boot` and
    /// `written_mono`, the boot session and the machine's continuous clock since boot in milliseconds; `written_build`, the
    /// writing build's stamp.
    private static let versionTwo: [StaticString] = [
        "ALTER TABLE command ADD COLUMN written_at INTEGER",
        "ALTER TABLE command ADD COLUMN written_boot BLOB",
        "ALTER TABLE command ADD COLUMN written_mono INTEGER",
        "ALTER TABLE command ADD COLUMN written_build BLOB",
    ]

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
