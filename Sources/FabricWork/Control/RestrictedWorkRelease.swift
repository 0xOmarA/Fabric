internal import FabricCore
package import FabricStore
internal import os

/// Reopens the intents a locked or suspended account parked (backbone 4.3 `accountRestricted`, 5.1; EI 1.11;
/// CR-W0-17, CR-W0-18).
///
/// A request the server refuses with `M_USER_LOCKED` or `M_USER_SUSPENDED` parks only the intent that made it:
/// other lanes keep running, because a suspended user may still redact, leave, verify, upload backups and delete
/// devices, and which actions a suspension refuses is the server's choice (client-server API, "Account
/// suspension"). Nothing else about the restriction is stored: the park is the record, and this release is the
/// only way such a park ends besides the user's own retry (`IntentControl.reopen` from the queue's Try Again).
///
/// The runtime calls it two ways. A lock refuses every authenticated request, so the first one that succeeds after
/// it proves the lock lifted, and `release` reopens every restricted park at once. A suspension lets `/sync` and
/// other reads succeed throughout, so nothing but a refused action itself can tell whether it still applies:
/// `reopenOldest` reopens one parked intent as a probe, and `probeVerdict` reads how it ended; only when the server
/// no longer refuses it does the runtime release the rest. A suspension also ends when the server answers a later
/// request of a kind it refused, such as the user's own retry or the same action submitted again, and the runtime
/// then releases every restricted park at once, as after a lock.
///
/// ```swift
/// _ = try await writer.write(origin, context: context) { txn throws(StoreFailure) in
///     try release.release(in: &txn)
/// }
/// ```
package struct RestrictedWorkRelease: Sendable {
    /// Reopens a parked intent.
    private let control: IntentControl

    /// A release over the runtime's kinds.
    package init(kinds: IntentKindRegistry) {
        control = IntentControl(kinds: kinds)
    }

    /// The intents parked `accountRestricted`, oldest first.
    package func parked(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IntentID] {
        Self.restricted(try snapshot.query(RestrictedParkQuery.parked, NoBindings()))
    }

    /// Reopens every intent parked `accountRestricted`; returns the reopened intents, oldest first. An intent of a
    /// kind this build does not know stays parked (`IntentControl.reopen` refuses it).
    @discardableResult
    package func release(in txn: inout WriteTransaction) throws(StoreFailure) -> [IntentID] {
        var reopened: [IntentID] = []
        for id in Self.restricted(try txn.query(RestrictedParkQuery.parked, NoBindings())) {
            if case .reopened = try control.reopen(id, in: &txn) {
                reopened.append(id)
            }
        }
        if !reopened.isEmpty {
            Log.intents.info("\(reopened.count, privacy: .public) intents parked by an account restriction reopened")
        }
        return reopened
    }

    /// Reopens the oldest intent parked `accountRestricted` that this build can reopen, as the probe of a
    /// suspension; nil when none is parked.
    package func reopenOldest(in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID? {
        for id in Self.restricted(try txn.query(RestrictedParkQuery.parked, NoBindings())) {
            if case .reopened = try control.reopen(id, in: &txn) {
                return id
            }
        }
        return nil
    }

    /// How the probe `id` stands in `snapshot`.
    ///
    /// Only a park with `accountRestricted` again counts as a refusal: any other end (the row gone because it
    /// succeeded, a failure with another code, another park) means the server answered without the restriction.
    package static func probeVerdict(of id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProbeVerdict {
        guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
            return .notRefused
        }
        switch header.state {
        case .pending, .awaitingObservation:
            return .unsettled
        case .parked:
            guard case .known(.accountRestricted) = header.parkReason else {
                return .notRefused
            }
            return .refused
        case .succeeded, .failed, .cancelled:
            return .notRefused
        }
    }

    /// The headers parked `accountRestricted`, by ID.
    private static func restricted(_ headers: [IntentHeader]) -> [IntentID] {
        headers.compactMap { header in
            guard case .known(.accountRestricted) = header.parkReason else {
                return nil
            }
            return header.id
        }
    }
}

/// How a reopened probe intent stands.
package enum ProbeVerdict: Sendable, Equatable {
    /// It has not settled yet: pending or waiting for its observation.
    case unsettled
    /// The server refused it with the restriction again; it is parked `accountRestricted`.
    case refused
    /// It ended some other way: the restriction no longer refuses it.
    case notRefused
}

/// The parked intents, oldest first.
private enum RestrictedParkQuery: StoreQuery {
    /// State 3 (parked).
    case parked

    /// No parameters.
    typealias Bindings = NoBindings
    /// One header.
    typealias Row = IntentHeader

    /// The SQL; served by `intent_runnable`, whose first column is the state.
    var sql: StaticString {
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace
        FROM intent WHERE state = 3 ORDER BY created_commit, intent_id
        """
    }
    /// `work`, whose table it reads.
    var module: SchemaModuleID { WorkModule.id }
}
