package import FabricCore
package import FabricSearch
package import FabricStore
internal import os

/// The account runtime's search damage sink (DC 14.8, CR-W6-3): FTS5 damage a message, room or people query met is
/// written as `SearchVerificationJob.requestRebuild(of: target)` by the account's owner, so the rebuild of the table
/// family the query read runs on the next drain. Every search the window builds reports here (`AccountSearches`).
///
/// A window's queries run on query-only readers, which cannot write the request; the owner can, and the app owns
/// every account while it runs (backbone 3.3). The owner is looked up when the damage is reported, without waiting for
/// an acquisition under way, because the query that met the damage waits for the report before it fails: while
/// another process owns the account the damage is logged, and the next query that meets it reports it again.
///
/// ```swift
/// let searches = AccountSearches(account: key, user: me, readers: readers, sender: sender, damage: AccountSearchDamage(account: key, coordinator: coordinator))
/// ```
package struct AccountSearchDamage: SearchDamageSink {
    /// The account whose search tables the queries read.
    private let account: AccountKey
    /// The process's ownership coordinator, which holds the account's runtime while this process owns it.
    private let coordinator: OwnershipCoordinator

    /// The sink of `account`'s searches, reaching its owner through `coordinator`.
    package init(account: AccountKey, coordinator: OwnershipCoordinator) {
        self.account = account
        self.coordinator = coordinator
    }

    /// Requests the rebuild of `target`, or logs why it could not.
    package func damaged(_ target: SearchRebuildTarget) async {
        switch await record(target) {
        case .requested:
            Log.search.error("a search query found damaged search tables; their rebuild is requested: \(String(describing: target), privacy: .public)")
        case .notOwnedHere:
            Log.search.fault(
                "a search query found damaged search tables while another process owns the account: \(String(describing: target), privacy: .public)")
        case .failed(let failure):
            Log.search.fault(
                "the rebuild of damaged search tables could not be requested: \(String(describing: target), privacy: .public), \(String(describing: failure), privacy: .public)"
            )
        }
    }

    /// Writes the rebuild request of `target` through the account's owner, and says whether it was written.
    package func record(_ target: SearchRebuildTarget) async -> SearchDamageRecording {
        guard let runtime = await coordinator.runtime(of: account) else {
            return .notOwnedHere
        }
        do {
            try await runtime.requestSearchRebuild(of: target)
            return .requested
        } catch {
            return .failed(error)
        }
    }
}

/// What reporting search damage did.
package enum SearchDamageRecording: Sendable, Equatable {
    /// The rebuild request is committed.
    case requested
    /// This process does not own the account now, so nothing could be written.
    case notOwnedHere
    /// The owner's transaction failed (the lease ended under it, the store refused the write).
    case failed(StoreFailure)
}
