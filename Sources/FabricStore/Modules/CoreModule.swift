/// FabricStore's own tables of the account store (backbone 3.2): the store's identity and commit counter,
/// the fencing generation, and the per-room quarantine bounded by keys.
///
/// The `schema_module` catalog that every database carries is created by `SchemaCatalog`, not by a module,
/// because it must exist before any module's version can be recorded.
package enum CoreModule: SchemaModule {
    /// `core`.
    package static let id = SchemaModuleID.core
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of backbone 3.2 (`store_meta`, `ownership`, `quarantine`, `quarantine_item`).
    package static let creation: [StaticString] = [
        """
        CREATE TABLE store_meta (
          id            INTEGER PRIMARY KEY CHECK (id = 1),
          store_id      BLOB    NOT NULL,
          commit_seq    INTEGER NOT NULL,
          lifecycle     INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE ownership (
          id               INTEGER PRIMARY KEY CHECK (id = 1),
          generation       INTEGER NOT NULL,
          holder_role      TEXT    NOT NULL,
          holder_pid       INTEGER NOT NULL,
          holder_build     INTEGER NOT NULL,
          acquired_commit  INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE quarantine (
          scope          TEXT    PRIMARY KEY,
          first_commit   INTEGER NOT NULL,
          last_commit    INTEGER NOT NULL,
          deltas         INTEGER NOT NULL,
          failure        TEXT    NOT NULL,
          first_raw      BLOB    NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE quarantine_item (
          scope          TEXT    NOT NULL,
          item_key       TEXT    NOT NULL,
          raw            BLOB    NOT NULL,
          commit_seq     INTEGER NOT NULL,
          PRIMARY KEY (scope, item_key)
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// SQL owned by `CoreModule`.
package protocol CoreStatement: ModuleStatement where Owner == CoreModule {}
