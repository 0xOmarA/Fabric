internal import FabricCore
internal import FabricStore

/// The app host's stand-in for the UI role's `ui.sqlite` (backbone 2.4, 3.1): a crash-safe file with
/// `CorruptionPolicy.recreate`, opened at start as the UI role opens its own, so BB-A29 can show that a damaged copy
/// is renamed aside and recreated while the account store stays untouched. The real file's schema is ES's; the host
/// keeps one marker table, which is all the opening needs.
enum HostUIStateModule: SchemaModule {
    /// `hostui`.
    static let id = SchemaModuleID("hostui")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    static let minWriterBuild = BuildFloor.anyBuild
    /// One marker table.
    static let creation: [StaticString] = [
        """
        CREATE TABLE host_ui_marker (
          id  INTEGER PRIMARY KEY CHECK (id = 1)
        ) STRICT
        """
    ]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// How a crash-safe file of the host opened.
enum CrashSafeOpening: Sendable, Equatable {
    /// As it was.
    case opened
    /// Damaged: renamed aside and created anew.
    case recreated

    /// The name events carry.
    var name: String {
        switch self {
        case .opened: "opened"
        case .recreated: "recreated"
        }
    }
}

/// Opens the app host's `ui.sqlite`.
enum HostUIState {
    /// The modules of the host's `ui.sqlite`.
    static var modules: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([HostUIStateModule.self])
        }
    }

    /// Opens (creating if missing, recreating if damaged) `ui.sqlite` under `paths` with the host's `syncs`, and keeps it
    /// open for the life of the process by returning it.
    static func open(_ paths: FabricPaths, syncs: StoreSyncs = .declared) async throws(StoreFailure) -> HostUIStateFile {
        let modules: SchemaModuleSet
        do {
            modules = try Self.modules
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "host ui module set: \(error)"))
        }
        switch try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: modules, profile: ConnectionProfile.host.making(syncs)) {
        case .opened(let database): return HostUIStateFile(database: database, opening: .opened)
        case .recreated(let database, _): return HostUIStateFile(database: database, opening: .recreated)
        }
    }
}

/// The open `ui.sqlite` of an app host.
struct HostUIStateFile: Sendable {
    /// The database, held open.
    let database: SharedDatabase
    /// How it opened.
    let opening: CrashSafeOpening
}
