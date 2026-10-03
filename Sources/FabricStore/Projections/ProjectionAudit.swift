package import FabricCore
internal import os

/// The projection audit (backbone 2.3, BB-A9): incremental results must equal a rebuild from primary data.
///
/// For each scope, one reader snapshot computes every projection's `digest` (what a rebuild would write) and
/// `storedDigest` (what is stored); only a difference is reported. `repair` then rewrites each mismatched
/// scope through `rebuild` in its own fenced transaction. Integration scenarios run `audit` after every
/// scenario and require an empty report (BB-A9, a weaker oracle that always runs beside a third-party state
/// oracle); production runs it in the app when idle, never in the agent.
///
/// ```swift
/// let report = try await ProjectionAudit(registry: registry, readers: pool).audit([.room(room)])
/// #expect(report.mismatches.isEmpty)
/// ```
package struct ProjectionAudit: Sendable {
    /// The projections to audit.
    private let registry: ProjectionRegistry
    /// The readers the digests are computed on, off the writer.
    private let readers: ReaderPool

    /// An audit of `registry` over `readers`.
    package init(registry: ProjectionRegistry, readers: ReaderPool) {
        self.registry = registry
        self.readers = readers
    }

    /// Compares every projection's rebuild digest with its stored digest for each scope.
    package func audit(_ scopes: [DirtyScope]) async throws(StoreFailure) -> ProjectionAuditReport {
        let entries = registry.entries
        var mismatches: [ProjectionMismatch] = []
        for scope in scopes {
            let found = try await readers.read { snapshot throws(StoreFailure) in
                try entries.map { entry throws(StoreFailure) -> ProjectionMismatch? in
                    let rebuilt = try entry.projection.digest(scope, from: snapshot)
                    let stored = try entry.projection.storedDigest(scope, in: snapshot)
                    return rebuilt == stored
                        ? nil : ProjectionMismatch(projection: entry.name, scope: scope, stored: stored, rebuilt: rebuilt)
                }
            }
            mismatches.append(contentsOf: found.value.compactMap(\.self))
        }
        mismatches.forEach { mismatch in
            Log.store.fault("projection \(mismatch.projection.rawValue, privacy: .public) differs from its rebuild")
        }
        return ProjectionAuditReport(scopesAudited: scopes.count, mismatches: mismatches)
    }

    /// Rebuilds every mismatched scope, one fenced transaction each.
    package func repair(_ report: ProjectionAuditReport, writer: FencedWriter, context: CommitContext, trace: TraceID)
        async throws(StoreFailure) -> [CommitRecord]
    {
        var records: [CommitRecord] = []
        for mismatch in report.mismatches {
            guard let entry = registry.entries.first(where: { $0.name == mismatch.projection }) else {
                continue
            }
            let projection = entry.projection
            let scope = mismatch.scope
            let committed = try await writer.write(.job(.projectionAudit, trace), context: context) { txn throws(StoreFailure) in
                try projection.rebuild(scope, in: &txn)
            }
            records.append(committed.record)
        }
        return records
    }
}

/// The result of one audit run.
package struct ProjectionAuditReport: Sendable, Equatable {
    /// How many scopes were audited.
    package let scopesAudited: Int
    /// Every projection scope whose stored rows differ from a rebuild.
    package let mismatches: [ProjectionMismatch]
}

/// One projection scope whose stored rows differ from a rebuild from primary data.
package struct ProjectionMismatch: Sendable, Hashable {
    /// The projection.
    package let projection: ProjectionName
    /// The scope.
    package let scope: DirtyScope
    /// The digest of the stored rows.
    package let stored: ProjectionDigest
    /// The digest of a rebuild.
    package let rebuilt: ProjectionDigest
}
