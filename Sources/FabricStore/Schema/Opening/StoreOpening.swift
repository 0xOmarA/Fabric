package import FabricCore
internal import FabricSQLite
internal import Foundation

/// Step 1 of DC 2.7's store open: readers on an account store, its identity, and what this build may do
/// with it. `StoreOpenOutcome` says where its shape departs from the one DC 2.7 lists.
///
/// Any process may call it, before and without ownership. It never writes: the catalog and the identity are
/// read on a connection that cannot write the file, and readers are `query_only` connections that never
/// checkpoint on close, so a store this build may not write stays byte-identical
/// (`newerSchemaOpensReadOnlyWithUnchangedHash`). A store that cannot be opened is a typed outcome with a
/// recovery screen; nothing falls back to an in-memory store (C81).
///
/// ```swift
/// switch try StoreOpening.openReaders(store, modules: modules, connections: .forRole(.app), profile: .app, sealing: keys) {
/// case .readable(let opened): showFirstPage(opened.readers, migrating: opened.schema != .current)
/// case .readOnly(let readers, let version): showReadOnlyBanner(readers, version)
/// case .missing, .unreadable, .corrupt, .sealingKeyUnavailable: showRecovery()
/// }
/// ```
package enum StoreOpening {
    /// Opens `connections` readers on the store if this build may read it, with the store's identity when it
    /// is readable. Only `ENOENT` from looking for the store file is `.missing`; any other failure of the lookup (a
    /// folder without search permission, an I/O error) throws, since the store may be there (`FilePresence`). The
    /// inspection connection and the readers count in `census` (backbone 6.4): a composition passes its own.
    package static func openReaders(
        _ store: StoreLocation, modules: SchemaModuleSet, connections: ReaderCount, profile: ConnectionProfile,
        sealing: any SealingKeyProvider, build: BuildNumber = BuildIdentity.buildNumber, census: ResourceCensus = .standalone()
    ) throws(StoreFailure) -> StoreOpenOutcome {
        switch FilePresence.of(store.paths.store) {
        case .present: break
        case .absent: return .missing
        case .unknown(let failure): throw failure
        }
        if case .unavailable(let reason) = sealing.currentSealingKey() {
            return .sealingKeyUnavailable(reason)
        }
        let inspection: StoreInspection
        do {
            inspection = try inspect(store, modules: modules, profile: profile, build: build, census: census)
        } catch .corrupt {
            return .corrupt
        }
        switch inspection {
        case .unreadable(let version):
            return .unreadable(version)
        case .readOnly(let version):
            return .readOnly(try readers(store, connections, profile, sealing, census), version)
        case .readable(let identity, let schema):
            return .readable(
                ReadableStore(readers: try readers(store, connections, profile, sealing, census), identity: identity, schema: schema))
        }
    }

    /// The catalog assessed, and the identity of a store this build may read, on a connection that cannot
    /// write the file, counted in `census`.
    private static func inspect(
        _ store: StoreLocation, modules: SchemaModuleSet, profile: ConnectionProfile, build: BuildNumber, census: ResourceCensus
    ) throws(StoreFailure) -> StoreInspection {
        let connection = try ConnectionOpener(kind: .accountStore, profile: profile, census: census)
            .open(store.paths.store, as: .inspection, mode: .existingOnly)
        defer { connection.close() }
        let records = try SchemaCatalog.records(on: connection)
        let verdict = SchemaVerdict(records: records, modules: modules, build: build, evolution: .ownerMigrated)
        switch verdict.access {
        case .unreadable(let version):
            return .unreadable(version)
        case .readOnly(let version):
            return .readOnly(version)
        case .writable:
            let schema: SchemaState = verdict.pending.isEmpty ? .current : .behind(pendingUnits: verdict.pending.count)
            return .readable(try StoreIdentityState.read(on: connection, records: records), schema)
        }
    }

    /// The reader pool, counted in `census`.
    private static func readers(
        _ store: StoreLocation, _ connections: ReaderCount, _ profile: ConnectionProfile,
        _ sealing: any SealingKeyProvider, _ census: ResourceCensus
    ) throws(StoreFailure) -> ReaderPool {
        try ReaderPool(store: store, connections: connections, profile: profile, sealing: sealing, census: census)
    }
}

/// What opening an account store's readers found (DC 2.7 step 1).
///
/// The shape departs from DC 2.7's `.readable(StoreIdentity, SchemaState)`, `.missing`,
/// `.readOnly(SchemaVersion)`, `.corrupt`, `.sealingKeyUnavailable(Unavailability)` in three ways (backbone
/// 10.5, recorded in 10.6):
/// - `readable` carries a `ReadableStore`: the open reader pool besides the identity and schema state, and
///   the identity as `StoreIdentityState`, because a store whose `store_identity` row is not written yet has
///   no `StoreIdentity` to report.
/// - `readOnly` carries the open reader pool besides the version, so the read-only banner shows the rows
///   without a second open; no identity is read from a store whose modules are newer than this build.
/// - `unreadable` is added: a module's reader floor above this build (backbone 3.8) is neither read-only nor
///   damaged, and no reader may be opened on it.
package enum StoreOpenOutcome: Sendable {
    /// Readable and writable by this build once it owns the store; readers are open.
    case readable(ReadableStore)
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

/// A store this build may read and, once it owns it, write: what the first frame and the startup state need.
package struct ReadableStore: Sendable {
    /// The open readers the first page is read from (DC 2.7 step 2).
    package let readers: ReaderPool
    /// The store's identity (DC 15), read before and without ownership.
    package let identity: StoreIdentityState
    /// Whether the owner still has schema work to run.
    package let schema: SchemaState
}

/// Whether a readable store is at this build's module versions.
package enum SchemaState: Sendable, Equatable {
    /// Every module is current.
    case current
    /// The owner still has units of schema work to run; repositories wait for them, bounded by 100 ms per
    /// unit, and the startup state reports `migrating` (DC 2.6).
    case behind(pendingUnits: Int)
}

/// What the inspection connection found, before any reader is opened.
private enum StoreInspection {
    /// A module's reader floor is above this build.
    case unreadable(SchemaVersion)
    /// This build may read but never write the store.
    case readOnly(SchemaVersion)
    /// This build may read and write the store.
    case readable(StoreIdentityState, SchemaState)
}
