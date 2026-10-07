package import FabricCore
package import FabricStore

/// One row the OS should show (`pending` or `delivered`) as the reconciler's plan reads it: identity, state,
/// revision and who added it, without the sealed payload.
///
/// A pass reads every live row of the account, and during a large catch-up those are thousands; carrying each
/// row's sealed payload (and opening the pending ones) made every pass copy and decrypt all of them, although a
/// pass adds at most `ReconcilerPlan.addLimit`. So the plan works on these headers, and only the rows it decides to
/// add have their payloads opened afterwards, at the revision read here (`PresentedSnapshot.open`).
package struct LiveRow: Sendable, Equatable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// Whether the OS was given the current revision.
    package let state: LiveState
    /// The row's revision.
    package let revision: Int64
    /// Whether the OS was ever given a revision of the row, and by which build.
    package let addition: LiveAddition

    /// A live row from its parts.
    package init(identifier: NotificationIdentifier, state: LiveState, revision: Int64, addition: LiveAddition) {
        self.identifier = identifier
        self.state = state
        self.revision = revision
        self.addition = addition
    }
}

/// Decodes the columns of `LiveRowQuery`.
extension LiveRow: SQLRowDecodable {
    /// Decodes one row; a state other than `pending` or `delivered`, or an unknown addition code, is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            identifier = try NotificationIdentifier(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        switch try row.code(PresentedState.self, 1) {
        case .pending: state = .pending
        case .delivered: state = .delivered
        case .withdrawn, .dismissed, .rejected: throw row.failure(1, .outOfRange)
        }
        revision = try row.int64(2)
        switch try row.int64(3) {
        case 0: addition = .never
        case 1: addition = .added(by: .running)
        case 2: addition = .added(by: .another)
        case let code: throw row.failure(3, .unknownCode(code))
        }
    }
}

/// The live states of a presented row.
package enum LiveState: Sendable, Equatable {
    /// Decided and not yet given to the OS at this revision.
    case pending
    /// The OS was given this revision.
    case delivered
}

/// Whether the OS was ever given a revision of a row (`added_revision`).
package enum LiveAddition: Sendable, Equatable {
    /// Never: a first present.
    case never
    /// A revision was added by this build.
    case added(by: AddingBuild)
}

/// Which build added a row's last added revision (`added_build`), compared in SQL with the running build so a pass
/// does not copy every row's build bytes.
package enum AddingBuild: Sendable, Equatable {
    /// The running build.
    case running
    /// Another build: under `codeIdentityBoundList` its notifications are not in this build's list (PN 1.8.5).
    case another
}

/// Reads every live row's header, ring lane first, then by decision; binds the running build's ID so the addition
/// column says whether this build made the last add.
enum LiveRowQuery: StoreQuery {
    /// Every live row.
    case all

    /// The running build's `FabricBuildID`.
    typealias Bindings = [UInt8]
    /// The header.
    typealias Row = LiveRow

    /// The SQL; the addition codes are those `LiveRow` decodes.
    var sql: StaticString {
        """
        SELECT identifier, state, revision,
          CASE WHEN added_revision IS NULL THEN 0 WHEN added_build = ?1 THEN 1 ELSE 2 END
        FROM notify_presented WHERE state IN (1, 2) ORDER BY lane DESC, decision_seq
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
