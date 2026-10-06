package import FabricCore
package import FabricStore

/// The sync pipeline's debug crash points (backbone 11 BB-A4, DC 20.3).
///
/// A crash test arms a point with `terminate` (a spawned host is killed there, B6) or `fail` (the single-process
/// variant: the caller throws an injected failure, which rolls back what the point guards and makes the engine
/// drop the response and request it again from the stored position). Release builds never act on rules.
///
/// | Point | Reached |
/// |-------|---------|
/// | `sync.afterParse` | after pass 1 indexed a response, before any unit |
/// | `e2ee.afterToDevice(k)` | EI's, before to-device event `k` of a head unit |
/// | `sync.beforeCommit` | at the end of every unit's body, inside its transaction |
/// | `sync.afterSegment(k)` | after unit `k` committed |
/// | `sync.afterStatePart(k)` | after a state part committed, `k` its unit index |
/// | `sync.afterCommitBeforePublish` | after the final unit committed, before the engine reports it |
package enum SyncCrashPoints {
    /// After pass 1.
    package static let afterParse = CrashPoint("sync.afterParse")
    /// At the end of a unit's body.
    package static let beforeCommit = CrashPoint("sync.beforeCommit")
    /// After the final unit committed, before the engine publishes its outcome.
    package static let afterCommitBeforePublish = CrashPoint("sync.afterCommitBeforePublish")

    /// After unit `index` committed.
    package static func afterSegment(_ index: Int) -> CrashPoint {
        CrashPoint("sync.afterSegment", index: index)
    }

    /// After the state part at unit `index` committed.
    package static func afterStatePart(_ index: Int) -> CrashPoint {
        CrashPoint("sync.afterStatePart", index: index)
    }

    /// The injected failure of an armed `fail` rule: a `storeInvariant` constraint naming the point.
    package static func injected(_ point: CrashPoint) -> StoreFailure {
        .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }
}

/// A failure's case name for logs.
extension StoreFailure {
    /// The case name without its payload.
    var caseName: String {
        name.caseName
    }
}
