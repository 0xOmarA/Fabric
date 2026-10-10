internal import FabricCore
package import FabricSearch
package import FabricStore

extension AccountRuntime {
    /// Requests the rebuild of `target` in one job transaction of this lease's writer (DC 14.8, CR-W6-3): FTS5 damage a
    /// search query met, which only a query may ever see (a damaged leaf page no write reads), so without this request
    /// it would never be repaired. The transaction carries `searchVerification`'s origin, the job that runs every
    /// rebuild; its commit wakes the job drain as every commit does, so the rebuild runs on the next drain of a process
    /// that drains app-only jobs.
    ///
    /// ```swift
    /// try await runtime.requestSearchRebuild(of: .directories)
    /// ```
    package nonisolated func requestSearchRebuild(of target: SearchRebuildTarget) async throws(StoreFailure) {
        _ = try await writer.write(.job(SearchVerificationJob.name, TraceID.random()), context: OwnerParts.plainContext(environment.time)) {
            txn throws(StoreFailure) in
            try SearchVerificationJob.requestRebuild(of: target, in: &txn)
        }
    }
}
