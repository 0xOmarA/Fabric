/// What a boundary knows about a fact (backbone 5.5). The cases are never collapsed.
///
/// Unknown, unavailable and absent are different answers: an absent one-time-key count is
/// `.unknown(.notReportedByServer)`, never zero; a locked Keychain is `.unavailable(.locked)`, never
/// "no key". Repository queries, credential and secret reads, capability and crypto-state lookups return
/// this (or a specific enum) instead of an `Optional` (lint L3).
///
/// ```swift
/// let age = Knowledge<EventAge>.unknown(.notReportedByServer)
/// ```
package enum Knowledge<Value: Sendable>: Sendable {
    /// Observed from an authoritative source.
    case known(Value)
    /// An authoritative, complete source showed there is no value.
    case confirmedAbsent
    /// Not observed yet, or only from incomplete data.
    case unknown(UnknownReason)
    /// The source could not answer.
    case unavailable(Unavailability)

    /// The same knowledge about a transformed value.
    package func map<Other: Sendable>(_ transform: (Value) -> Other) -> Knowledge<Other> {
        switch self {
        case .known(let value): .known(transform(value))
        case .confirmedAbsent: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }
}

/// Knowledge of equatable values compares case by case.
extension Knowledge: Equatable where Value: Equatable {}

/// Knowledge of hashable values can key sets and dictionaries.
extension Knowledge: Hashable where Value: Hashable {}

/// Why a fact is unknown.
package enum UnknownReason: Sendable, Hashable {
    /// Nothing loaded yet.
    case notYetLoaded
    /// Only a partial view exists (lazy-loaded, windowed).
    case partialData
    /// The server omitted an optional field.
    case notReportedByServer
    /// Continuity was lost after the last observation.
    case staleAfterContinuityLoss
}

/// Why a source could not answer.
package enum Unavailability: Sendable, Hashable {
    /// Locked.
    case locked
    /// Needs user interaction not allowed here.
    case interactionRequired
    /// Access denied.
    case denied
    /// Another transient status, with its OS code.
    case transient(code: Int32)
}

/// Whether a collection is complete.
package enum Completeness: Sendable, Equatable {
    /// Complete as of the commit that established it.
    case complete(asOf: CommitSeq)
    /// Partial.
    case partial(UnknownReason)
}
