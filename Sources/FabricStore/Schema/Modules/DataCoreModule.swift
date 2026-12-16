/// DC's additions to the account store's `core` tables (DC 3.1): interned identifiers, the store's bound
/// identity and the progress rows of resumable data migrations.
///
/// DC 3.1 lists these tables under module `core`. They live in a module of their own, `datacore`, registered
/// right after `core`, because `CoreModule` is FabricStore's engine module of backbone 3.2 and versions
/// independently of DC's tables. This departs from DC 3.1 and from backbone 3.2's `schema_module` list, so it
/// goes through backbone 10.5 as a change to be recorded in backbone 10.6. The tables and columns are exactly
/// DC 3.1's.
///
/// Every other DC, EI and PN table refers to `room_nid`, `user_nid` and `event_nid` integers instead of
/// repeating identifier text (backbone 8.5, DC 2.5); `Interning.swift` is the only writer of the three
/// `*_ref` tables. The text columns' `UNIQUE` constraints use SQLite's `BINARY` collation, which compares
/// bytes exactly as `ByteIdentified` equality does, so two identifiers that differ only by Unicode
/// normalisation intern to two rows.
package enum DataCoreModule: SchemaModule {
    /// `datacore`.
    package static let id = SchemaModuleID.dataCore
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of DC 3.1.
    package static let creation: [StaticString] = [
        "CREATE TABLE room_ref (room_nid INTEGER PRIMARY KEY, room_id TEXT NOT NULL UNIQUE) STRICT",
        "CREATE TABLE user_ref (user_nid INTEGER PRIMARY KEY, user_id TEXT NOT NULL UNIQUE) STRICT",
        """
        CREATE TABLE event_ref (
          event_nid INTEGER PRIMARY KEY,
          event_id  TEXT    NOT NULL UNIQUE,
          room_nid  INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE store_identity (
          id            INTEGER PRIMARY KEY CHECK (id = 1),
          user_nid      INTEGER NOT NULL,
          device_id     TEXT    NOT NULL,
          created_build INTEGER NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE migration_job (
          job_id     TEXT    PRIMARY KEY,
          cursor     BLOB    NOT NULL,
          processed  INTEGER NOT NULL,
          total      INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

extension SchemaModuleID {
    /// DC's additions to `core` (DC 3.1).
    package static let dataCore = SchemaModuleID("datacore")
    /// FabricSync's tables (DC 3.2 to 3.5).
    package static let sync = SchemaModuleID("sync")
    /// FabricSearch's tables (DC 3.6).
    package static let search = SchemaModuleID("search")
}

/// SQL owned by `DataCoreModule`.
package protocol DataCoreStatement: ModuleStatement where Owner == DataCoreModule {}
