package import FabricCore
package import Foundation

/// The generic crash points of every store write (DC 20.3): one pair around each `COMMIT`, plus the ownership
/// bump.
///
/// Named points mark places inside a component's work; these mark every transaction boundary without any
/// component naming them, so a crash matrix can kill a world before and after each commit of each file. Each
/// carries the file it writes, which binds an out-of-scope reach to the crash world whose root holds the file.
/// Debug builds only: in release `reach()` is a constant `.proceed`.
///
/// | Point | Where |
/// |-------|-------|
/// | `store.beforeCommit`, `store.afterCommit` | `FencedWriter.write`, just before `COMMIT` and right after it, before the change feed publishes |
/// | `shared.<kind>.beforeCommit`, `shared.<kind>.afterCommit` | every `SharedDatabase` transaction, including the schema steps of opening |
/// | `lease.afterBump` | `FileLeaseAcquirer`, after the generation bump commits, before the lease is handed back |
///
/// ```swift
/// try CrashSite.reach(CommitBoundary.store(.beforeCommit, file: store.paths.store))
/// ```
package enum CommitBoundary {
    /// The fenced account store's boundary of `phase` on `file`.
    package static func store(_ phase: CommitPhase, file: URL) -> CrashPoint {
        CrashPoint("store.\(phase.name)", writing: file)
    }

    /// A shared database's boundary of `phase` on `file`, named by the database's kind.
    package static func shared(_ kind: StoreFileKind, _ phase: CommitPhase, file: URL) -> CrashPoint {
        CrashPoint("shared.\(kind.boundaryName).\(phase.name)", writing: file)
    }

    /// The point after the ownership generation bump of the account store `file` committed.
    package static func leaseAfterBump(file: URL) -> CrashPoint {
        CrashPoint("lease.afterBump", writing: file)
    }
}

/// Which side of a `COMMIT` a boundary is on.
package enum CommitPhase: Sendable, Hashable, CaseIterable {
    /// Every statement ran; `COMMIT` has not.
    case beforeCommit
    /// `COMMIT` returned; nothing after it (publication, the caller's next step) ran.
    case afterCommit

    /// The phase as it appears in the point name.
    var name: String {
        switch self {
        case .beforeCommit: "beforeCommit"
        case .afterCommit: "afterCommit"
        }
    }
}

extension StoreFileKind {
    /// The kind as it appears in a `shared.<kind>` point name.
    package var boundaryName: String {
        switch self {
        case .accountStore: "accountStore"
        case .inbox: "inbox"
        case .registry: "registry"
        case .agentStatus: "agentStatus"
        case .uiState: "uiState"
        }
    }
}
