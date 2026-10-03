/// FabricSync's schema module `sync` (DC 3.2 to 3.5): the sync position, rooms, state and membership, events,
/// timelines and gaps, receipts, account data, outgoing items, caches, and the outputs of DC's projections.
///
/// Declared in FabricStore rather than FabricSync because FabricSearch reads `sync` tables with statements of
/// its own and cannot import FabricSync (DC 1.3); `SearchModule.syncVersion` records the version those
/// statements were written against. `AccountRuntime` (PN) registers it with the other account-store modules
/// through FabricSync's `AccountSchema`.
///
/// All tables are `STRICT`. `NULL` appears only in columns whose Swift side is an `Optional` whose absence is
/// certain, and each such column is pinned by a `CHECK` to the enum column that decides it. The four `-1`
/// placeholders in composite primary keys (DC 3.5, DC 22 row 22.10) are pinned the same way and never leave
/// the repository layer. Codes of enum columns are the `PersistedCode` enums of `Schema/Codes/`.
package enum SyncModule: SchemaModule {
    /// `sync`.
    package static let id = SchemaModuleID.sync
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The tables of DC 3.2 to 3.5, in section order.
    package static let creation: [StaticString] =
        SyncTables.positionAndRooms + SyncTables.eventsAndTimeline + SyncTables.localState + SyncTables.projections
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The DDL of module `sync`, one array per section of DC 3, split across files by section.
enum SyncTables {}
