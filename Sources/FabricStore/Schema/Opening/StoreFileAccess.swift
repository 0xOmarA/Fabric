package import FabricCore
internal import FabricSQLite
package import Foundation
internal import Synchronization

/// Keeps the shared WAL index alive between launch's catalog check and opening the selected account.
/// The connections have finished their statements. They hold no snapshot and cannot be queried again.
/// Even a machine with many inactive account folders holds at most one app reader pool's worth of files.
package final class LaunchCatalogs: Sendable {
    private let idle = Mutex<[Inspection]>([])

    private actor Inspection {
        private let connection: SQLiteConnection

        init(_ connection: sending SQLiteConnection) {
            self.connection = connection
        }
    }

    package init() {}

    fileprivate func hold(_ connection: sending SQLiteConnection) {
        let inspection = Inspection(connection)
        idle.withLock { connections in
            if connections.count < ReaderCount.forRole(.app).value {
                connections.append(inspection)
            }
        }
    }

    /// Release the read-only handles once the launch selection has opened, including sign-in and error pages.
    package func close() {
        idle.withLock { $0.removeAll() }
    }
}

/// What a build may do with one database file, read from its catalog without writing anything (backbone 3.8): the check an
/// older copy of Fabric makes before it opens, registers or writes anything, so it can step aside when a newer copy has
/// already moved the Mac's data past what it understands.
///
/// The catalog is read on a connection opened read-only (`SQLITE_OPEN_READONLY`), on a dedicated thread, and a missing file
/// is never created: the file stays byte-identical whatever the answer (`theCheckWritesNothing`).
///
/// ```swift
/// switch try await StoreFileAccess.read(paths.account(key).store, kind: .accountStore, modules: accountModules, profile: .app) {
/// case .absent, .present(.writable): break
/// case .present(.readOnly(let version)), .present(.unreadable(let version)): stepAside(version)
/// }
/// ```
package enum StoreFileAccess {
    /// What `build` may do with the file at `url` of `kind`, under the kind's evolution rule and `modules` (the modules
    /// this build registers for the file; for an additive file only the floors decide, so any set of the file's modules
    /// gives the same answer); `.absent` when no file is there. A file that cannot be read throws as its open would
    /// (`corrupt`, `io`), and the caller's normal open reports it.
    package static func read(
        _ url: URL, kind: StoreFileKind, modules: SchemaModuleSet, profile: ConnectionProfile, build: BuildNumber = BuildIdentity.buildNumber,
        census: ResourceCensus = .standalone(), keeping catalogs: LaunchCatalogs? = nil
    ) async throws(StoreFailure) -> FileAccessReading {
        let result = await DedicatedThread.run(.localWork) {
            Result { () throws(StoreFailure) in
                try assess(url, kind: kind, modules: modules, profile: profile, build: build, census: census, keeping: catalogs)
            }
        }
        return try result.get()
    }

    /// The assessment, on the calling thread.
    private static func assess(
        _ url: URL, kind: StoreFileKind, modules: SchemaModuleSet, profile: ConnectionProfile, build: BuildNumber,
        census: ResourceCensus, keeping catalogs: LaunchCatalogs?
    ) throws(StoreFailure) -> FileAccessReading {
        switch FilePresence.of(url) {
        case .present: break
        case .absent: return .absent
        case .unknown(let failure): throw failure
        }
        let connection = try ConnectionOpener(kind: kind, profile: profile, census: census).open(url, as: .inspection)
        let tables = try StatementRunner.rows(CatalogPresenceQuery.count, NoBindings(), on: connection)
        let records = tables.first == 1 ? try SchemaCatalog.records(on: connection) : []
        let access = SchemaVerdict(records: records, modules: modules, build: build, evolution: kind.evolution).access
        if let catalogs, kind == .accountStore, case .writable = access {
            catalogs.hold(connection)
        } else {
            connection.close()
        }
        return .present(access)
    }
}

/// What `StoreFileAccess` found.
package enum FileAccessReading: Sendable, Equatable {
    /// No file is there.
    case absent
    /// The file, and what this build may do with it.
    case present(SchemaAccess)
}
