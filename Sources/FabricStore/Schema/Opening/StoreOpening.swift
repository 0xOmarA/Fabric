package import FabricCore
internal import FabricSQLite
internal import Foundation

/// Step 1 of DC 2.7's store open: readers on an account store, with what this build may do with it.
///
/// Any process may call it, before and without ownership. It never writes: the catalog is read on a
/// connection that cannot write the file, and readers are `query_only` connections that never checkpoint
/// on close, so a store this build may not write stays byte-identical
/// (`newerSchemaOpensReadOnlyWithUnchangedHash`). A store that cannot be opened is a typed outcome with a
/// recovery screen; nothing falls back to an in-memory store (C81).
///
/// ```swift
/// switch try StoreOpening.openReaders(store, modules: modules, connections: .forRole(.app), profile: .app, sealing: keys) {
/// case .readable(let readers, .current): showFirstPage(readers)
/// case .readable(let readers, .behind): showFirstPageWhileTheOwnerMigrates(readers)
/// case .readOnly(let readers, let version): showReadOnlyBanner(readers, version)
/// case .missing, .unreadable, .corrupt, .sealingKeyUnavailable: showRecovery()
/// }
/// ```
package enum StoreOpening {
    /// Opens `connections` readers on the store if this build may read it.
    package static func openReaders(
        _ store: StoreLocation, modules: SchemaModuleSet, connections: ReaderCount, profile: ConnectionProfile,
        sealing: any SealingKeyProvider, build: BuildNumber = BuildIdentity.buildNumber
    ) throws(StoreFailure) -> StoreOpenOutcome {
        guard FileManager.default.fileExists(atPath: store.paths.store.path(percentEncoded: false)) else {
            return .missing
        }
        if case .unavailable(let reason) = sealing.currentSealingKey() {
            return .sealingKeyUnavailable(reason)
        }
        let verdict: SchemaVerdict
        do {
            verdict = try inspect(store, modules: modules, profile: profile, build: build)
        } catch .corrupt {
            return .corrupt
        }
        switch verdict.access {
        case .unreadable(let version):
            return .unreadable(version)
        case .readOnly(let version):
            return .readOnly(try readers(store, connections, profile, sealing), version)
        case .writable:
            let state: SchemaState = verdict.pending.isEmpty ? .current : .behind(pendingUnits: verdict.pending.count)
            return .readable(try readers(store, connections, profile, sealing), state)
        }
    }

    /// The catalog assessed on a connection that cannot write the file.
    private static func inspect(
        _ store: StoreLocation, modules: SchemaModuleSet, profile: ConnectionProfile, build: BuildNumber
    ) throws(StoreFailure) -> SchemaVerdict {
        let connection = try ConnectionOpener(kind: .accountStore, profile: profile)
            .open(store.paths.store, as: .inspection, mode: .existingOnly)
        defer { connection.close() }
        return SchemaVerdict(
            records: try SchemaCatalog.records(on: connection), modules: modules, build: build,
            evolution: .ownerMigrated)
    }

    /// The reader pool.
    private static func readers(
        _ store: StoreLocation, _ connections: ReaderCount, _ profile: ConnectionProfile,
        _ sealing: any SealingKeyProvider
    ) throws(StoreFailure) -> ReaderPool {
        try ReaderPool(store: store, connections: connections, profile: profile, sealing: sealing)
    }
}

/// What opening an account store's readers found (DC 2.7 step 1).
package enum StoreOpenOutcome: Sendable {
    /// Readable and writable by this build once it owns the store; readers are open.
    case readable(ReaderPool, SchemaState)
    /// No store exists at the location.
    case missing
    /// A module is newer than this build, or its writer floor excludes it: readers are open, and the store
    /// is never written or deleted by this build (backbone 3.8).
    case readOnly(ReaderPool, SchemaVersion)
    /// A module's reader floor is above this build: nothing may read it.
    case unreadable(SchemaVersion)
    /// The file is damaged; the account store follows `salvageReadOnly` (backbone 2.4).
    case corrupt
    /// The sealing key is not available now (C29).
    case sealingKeyUnavailable(Unavailability)
}

/// Whether a readable store is at this build's module versions.
package enum SchemaState: Sendable, Equatable {
    /// Every module is current.
    case current
    /// The owner still has units of schema work to run; repositories wait for them, bounded by 100 ms per
    /// unit, and the startup state reports `migrating` (DC 2.6).
    case behind(pendingUnits: Int)
}
