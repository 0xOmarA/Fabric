package import FabricCore
package import FabricStore

/// How much of a room's current state the store holds (DC 6.7): the decoded form of `room_meta`'s
/// `state_coverage`, `state_stale_reason` and `state_coverage_commit`.
///
/// A reader asking for a state key uses it to tell "absent" from "not known": a key missing from a room with
/// `full` coverage, or with `summaryTypes` coverage when the type is one of `SummaryStateTypes`, is confirmed
/// absent; anywhere else it is unknown.
///
/// ```swift
/// switch meta.stateCoverage {
/// case .full: ...                      // every type is known
/// case .summaryTypes: ...              // the skeleton's types are known
/// case .stale(let reason, _): ...      // nothing missing may be read as absent
/// }
/// ```
package enum RoomStateCoverage: Sendable, Hashable {
    /// Only the skeleton's summary types are complete, as of the commit.
    case summaryTypes(asOf: CommitSeq)
    /// The complete current state, as of the commit.
    case full(asOf: CommitSeq)
    /// Known to be out of date since the commit, for the reason given.
    case stale(StaleReason, since: CommitSeq)

    /// Whether a key of `type` that has no valid row is confirmed absent, or why it is only unknown. Member
    /// keys are not judged here: their absence follows the member coverage (`RoomFacts.state`).
    package func absence(of type: EventType) -> StateKeyAbsence {
        switch self {
        case .full:
            .confirmed
        case .summaryTypes:
            SummaryStateTypes.contains(type) ? .confirmed : .unknown(.partialData)
        case .stale(.continuityLost, _):
            .unknown(.staleAfterContinuityLoss)
        case .stale(.epochChanged, _), .stale(.repairing, _), .stale(.applyingParts, _), .stale(.laggingStateAfter, _):
            .unknown(.partialData)
        }
    }

    /// Whether the room's encryption waits for a state refresh: a stream delta's `state_after` lacked a later event its
    /// own timeline carries for a key that decides who gets the room's keys (DC 6.10), and no complete snapshot fetched
    /// after that delta has landed since.
    package var awaitsRefresh: Bool {
        guard case .stale(.laggingStateAfter, _) = self else {
            return false
        }
        return true
    }

    /// Whether a snapshot fetched at `issuedAt` predates the delta that left the room awaiting a refresh, so it cannot
    /// end the wait: its answer may be the state that delta's `state_after` lagged behind.
    func awaitsRefresh(after issuedAt: CommitSeq) -> Bool {
        guard case .stale(.laggingStateAfter, let since) = self else {
            return false
        }
        return since > issuedAt
    }

    /// The persisted code of the coverage.
    var code: StateCoverage {
        switch self {
        case .summaryTypes: .summaryTypes
        case .full: .full
        case .stale: .stale
        }
    }

    /// The stale reason column: present iff stale.
    var staleReason: StaleReason? {
        switch self {
        case .stale(let reason, _): reason
        case .summaryTypes, .full: nil
        }
    }

    /// The commit that established the value.
    var commit: CommitSeq {
        switch self {
        case .summaryTypes(let commit), .full(let commit), .stale(_, let commit): commit
        }
    }
}

/// What a missing state key means under the room's coverage.
package enum StateKeyAbsence: Sendable, Hashable {
    /// The coverage proves the key does not exist.
    case confirmed
    /// The coverage cannot tell.
    case unknown(UnknownReason)
}

/// The state types of the skeleton filter (DC 6.2 `skeleton(.initialLogin)`): the types a room with
/// `summaryTypes` coverage holds completely.
///
/// The skeleton request and the coverage readers must agree on this list, so it is declared once here and the
/// sync engine's filter is built from it (W6.1).
package enum SummaryStateTypes {
    /// The types, in the filter's order.
    package static let types: [String] = [
        "m.room.create", "m.room.name", "m.room.avatar", "m.room.canonical_alias", "m.room.topic", "m.room.encryption",
        "m.room.tombstone", "m.room.join_rules", "m.room.history_visibility", "m.room.power_levels", "m.room.member",
        "m.space.child", "m.space.parent", "m.room.server_acl", "m.room.policy",
    ]

    /// Whether `type` is one of the summary types (compared by bytes, backbone 8.5).
    package static func contains(_ type: EventType) -> Bool {
        types.contains { $0.utf8.elementsEqual(type.rawValue.utf8) }
    }
}

/// The persisted codes of `UnknownReason` in `room_meta.member_partial_reason` (DC 3.2). Codes follow the
/// declaration order of backbone 5.5 and are append-only.
enum UnknownReasonCode {
    /// The code of `reason`.
    static func code(of reason: UnknownReason) -> Int64 {
        switch reason {
        case .notYetLoaded: 1
        case .partialData: 2
        case .notReportedByServer: 3
        case .staleAfterContinuityLoss: 4
        }
    }

    /// The reason a stored code names, or `nil` for a code this build does not know.
    static func reason(of code: Int64) -> UnknownReason? {
        switch code {
        case 1: .notYetLoaded
        case 2: .partialData
        case 3: .notReportedByServer
        case 4: .staleAfterContinuityLoss
        default: nil
        }
    }
}
