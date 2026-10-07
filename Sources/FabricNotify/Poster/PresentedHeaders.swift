package import FabricCore
package import FabricStore

/// One live `notify_presented` row (`pending` or `delivered`) without its sealed payload: what the reconciler's plan
/// decides from (PN 1.8.3 steps 2 to 5).
///
/// A pass reads every live row, and a backlog can hold tens of thousands of them (1,500 rooms of live messages
/// before the add limit drains them, BB-A22), so the snapshot carries only the columns the rules read: the payload
/// is opened later for the at most `ReconcilerPlan.addLimit` rows the pass adds (`PresentedSnapshot.requests`), and
/// the adding build is compared in SQL, so no row carries a build ID either. The agent's footprint budget of
/// backbone 9.1 depends on it.
package struct PresentedHeader: Sendable, Equatable, SQLRowDecodable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// Its lane.
    package let lane: PresentLane
    /// Its state.
    package let state: LiveState
    /// `notify_state.next_decision_seq` at the latest decision.
    package let decisionSeq: Int64
    /// Incremented by every present or update decision.
    package let revision: Int64
    /// The revision the OS was last given, and whether this build gave it.
    package let added: PresentedAddition?

    /// Decodes the columns of `PresentedHeaderQuery`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            identifier = try NotificationIdentifier(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        lane = try row.code(PresentLane.self, 1)
        state = try Self.liveState(try row.code(PresentedState.self, 2), row: row)
        decisionSeq = try row.int64(3)
        revision = try row.int64(4)
        switch (try row.optionalInt64(5), try row.optionalInt64(6)) {
        case (let revision?, 1): added = PresentedAddition(revision: revision, by: .thisBuild)
        case (let revision?, 0): added = PresentedAddition(revision: revision, by: .anotherBuild)
        case (nil, nil): added = nil
        default: throw row.failure(5, .outOfRange)
        }
    }

    /// The row's revision.
    package var current: PresentedRevision {
        PresentedRevision(identifier: identifier, revision: revision)
    }

    /// The live state of a row the query selected; any other state is a row the query should not have returned.
    private static func liveState(_ state: PresentedState, row: borrowing RowCursor) throws(StoreFailure) -> LiveState {
        switch state {
        case .pending: return .pending
        case .delivered: return .delivered
        case .withdrawn, .dismissed, .rejected: throw row.failure(2, .outOfRange)
        }
    }
}

/// The two states in which a row is live: the OS should show it.
package enum LiveState: Sendable, Equatable {
    /// Decided; the reconciler has not given the OS this revision.
    case pending
    /// The OS holds this revision.
    case delivered
}

/// The record of the reconciler's last add of a row, as a pass compares it with its own build.
package struct PresentedAddition: Sendable, Equatable {
    /// The revision added.
    package let revision: Int64
    /// Which build added it.
    package let by: AddingBuild

    /// A record from its parts.
    package init(revision: Int64, by: AddingBuild) {
        self.revision = revision
        self.by = by
    }
}

/// Whether the build that last added a row is the running one (PN 1.8.5).
package enum AddingBuild: Sendable, Equatable {
    /// The running build added it.
    case thisBuild
    /// Another build added it.
    case anotherBuild
}

/// Reads every live row's header in no particular order (no index orders the live rows, and SQLite's sorter would
/// hold a copy of all of them; `PresentedSnapshot.live` sorts in place); the adding build is compared with the bound
/// build ID in SQL (`NULL` when the row was never added).
enum PresentedHeaderQuery: StoreQuery {
    /// Every live row.
    case all

    /// The running build's ID.
    typealias Bindings = [UInt8]
    /// The header.
    typealias Row = PresentedHeader

    /// The SQL.
    var sql: StaticString {
        """
        SELECT identifier, lane, state, decision_seq, revision, added_revision, added_build = ?1
        FROM notify_presented WHERE state IN (1, 2)
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
