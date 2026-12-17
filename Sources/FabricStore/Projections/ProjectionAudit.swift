internal import FabricCore
internal import os

/// Compare stored projections with the facts in the same reader snapshot.
/// Only the projection name and affected scope travel to the repair path.
package struct ProjectionAudit: Sendable {
    private let registry: ProjectionRegistry
    private let readers: ReaderPool

    package init(registry: ProjectionRegistry, readers: ReaderPool) {
        self.registry = registry
        self.readers = readers
    }

    /// Checks each requested scope off the writer.
    package func audit(_ scopes: [DirtyScope]) async throws(StoreFailure) -> ProjectionAuditReport {
        let entries = registry.entries
        var mismatches: [ProjectionMismatch] = []
        for scope in scopes {
            let found = try await readers.read { snapshot throws(StoreFailure) in
                var different: [ProjectionMismatch] = []
                for entry in entries where try !entry.projection.matchesRebuild(scope, in: snapshot) {
                    different.append(ProjectionMismatch(projection: entry.name, scope: scope))
                }
                return different
            }
            mismatches.append(contentsOf: found.value)
        }
        mismatches.forEach { mismatch in
            Log.store.fault("projection \(mismatch.projection.rawValue, privacy: .public) differs from its rebuild")
        }
        return ProjectionAuditReport(scopesAudited: scopes.count, mismatches: mismatches)
    }
}

/// A summary of the scopes checked in this pass.
package struct ProjectionAuditReport: Sendable, Equatable {
    /// How many scopes were audited.
    package let scopesAudited: Int
    /// Every projection scope whose stored rows differ from a rebuild.
    package let mismatches: [ProjectionMismatch]
}

/// One projection scope whose stored rows differ from a rebuild from primary data.
package struct ProjectionMismatch: Sendable, Hashable {
    package let projection: ProjectionName
    package let scope: DirtyScope
}
