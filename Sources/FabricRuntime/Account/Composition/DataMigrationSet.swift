internal import FabricNotify
package import FabricStore
internal import FabricSync
internal import FabricWork

/// The data migrations an account runtime registers as deferred jobs (DC 2.6, 5.5): each one runs as a
/// `DataMigrationJob`, `anyOwner`, one bounded chunk per fenced transaction, so an account only the agent serves is
/// migrated by the agent within its footprint budget (attack R2-INTEGRITY-14, R3-PERFORMANCE-09).
///
/// Every production composition root uses `current`, the migrations this build releases. The agent role of
/// a bundle assembled for a test suite can choose a fixture migration instead (`AgentLaunchOptions`), so
/// `AgentBundleGuiTests/agentRunsDataJobInChunksToItsEnd` checks the agent running a data job to its end before any
/// release ships one, and `AgentBundleGuiReportTests/dataJobFootprintReport` reports its footprint meanwhile; a
/// production bundle never does.
///
/// ```swift
/// let environment = RuntimeEnvironment(..., migrations: try DataMigrationSet([FixtureMigration()]))
/// // OwnerAssembly:
/// try context.migrations.register(into: &jobs)
/// ```
package struct DataMigrationSet: Sendable {
    /// The migrations, each with its own identifier.
    private let migrations: [any DataMigration]

    /// The migrations this build releases.
    package static let current = DataMigrationSet(validated: [ActivityHistoryMigration()])

    /// A set of `migrations`; two with one identifier are refused, as `DataMigrationCatalog` refuses them.
    package init(_ migrations: [any DataMigration]) throws(DataMigrationCatalogError) {
        var seen: Set<DataMigrationJobID> = []
        for migration in migrations {
            guard seen.insert(type(of: migration).id).inserted else {
                throw .duplicateJob(type(of: migration).id)
            }
        }
        self.migrations = migrations
    }

    /// The identifiers of the set's migrations, in registration order.
    package var identifiers: [DataMigrationJobID] {
        migrations.map { type(of: $0).id }
    }

    /// Registers each migration's deferred job with `jobs`.
    func register(into jobs: inout DeferredJobRegistry) throws(JobRegistrationError) {
        for migration in migrations {
            try Self.register(migration, into: &jobs)
        }
    }

    /// Registers the job of one migration, opened to its concrete type.
    private static func register<Migration: DataMigration>(_ migration: Migration, into jobs: inout DeferredJobRegistry)
        throws(JobRegistrationError)
    {
        try jobs.register(DataMigrationJob(migration))
    }

    /// Wraps migrations known to have distinct identifiers.
    private init(validated migrations: [any DataMigration]) {
        self.migrations = migrations
    }
}
