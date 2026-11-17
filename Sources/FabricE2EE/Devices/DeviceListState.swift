package import FabricCore

/// What Fabric knows about one user's device list (EI 1.14; the mandatory cases of backbone 5.5).
///
/// `tracked_user.list_state` stores the case, `fresh_seq` the commit of `fresh` and `failures` the count of
/// `failing`. Only `neverQueried` and `dirty` lists are queried by the query loop; a `failing` list is marked dirty
/// again when the server reports a change for the user, when a send needs it (`DeviceListReadiness`, which then does
/// not wait for it), and by the owner's timer after a pause that doubles with each failure from 1 minute to an hour
/// (`FailingListRetries`, the audit's A-2), so a dead remote server costs a bounded number of requests while the
/// account idles (C75) and a server that recovers is asked again.
package enum DeviceListState: Sendable, Equatable {
    /// Not yet queried since the user became tracked.
    case neverQueried
    /// Matches the server as of this commit.
    case fresh(asOf: CommitSeq)
    /// The server signalled a change, or continuity was lost, after the last applied query.
    case dirty
    /// The last queries failed; the stored list (if any) is stale.
    case failing(consecutiveFailures: Int64)
}

/// `tracked_user.dirty_gen`: how many times a user's list was marked dirty.
///
/// A query records the generation of every user at issue; its response marks a user `fresh` only if the
/// generation is unchanged when it is applied, so a change signalled while the request was in flight is never
/// lost (the spec's guard against overlapping `/keys/query` requests, as a column comparison, EI 1.14).
package struct DirtyGeneration: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The count, from 0.
    package let value: Int64

    /// Validates a generation read from storage or a payload.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// Orders by count.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// The decimal count; generations reveal nothing.
    package var description: String { String(value) }
}

/// When the server last confirmed a user's list (`tracked_user.validated_at`, EI E9).
package enum ListValidation: Sendable, Equatable {
    /// No applied query carried the homeserver's `Date`.
    case never
    /// The homeserver's time of the last applied query.
    case at(ServerInstant)
}
