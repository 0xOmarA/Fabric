import FabricCore

/// The crash worlds' production hooks are not test actions; comments and strings name the rest.
enum Lease {
    /// Holds the lock in the task's crash world (`CrashScope.abandon()`, `CrashPoints.withRules`).
    static func hold(_ lock: any WorldHeldLock, at boundary: CrashBoundary) {
        CrashPoints.scope?.hold(lock)
        // SQLiteTestVFS.installAsDefault(); StoreTemplates.clone(); import FabricTestStore
        _ = "SQLiteTestVFS CrashPause StoreTemplates"
        _ = SQLiteTestVFSName.self
        _ = MyCrashPauseCounter.self
    }
}
