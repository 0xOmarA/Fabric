// Persisted codes of DC 3.3's event, timeline and gap tables. Codes are append-only.

/// `event.decode` and `account_data.decode`: how far a stored item decoded (backbone 8.2).
package enum DecodeOutcome: Int64, PersistedCode, CaseIterable {
    /// Decoded as a type Fabric models.
    case valid = 1
    /// Well-formed but of a type Fabric does not model; kept verbatim.
    case unrecognized = 2
    /// Failed its type's grammar; kept for display as a placeholder, never failing its batch.
    case malformed = 3
}

/// `event.redaction`: whether `raw` holds the redacted form (DC 8.7).
package enum RedactionState: Int64, PersistedCode, CaseIterable {
    /// Not redacted.
    case none = 1
    /// Redacted by `redacted_by`; `raw` holds the room version's redacted form.
    case redacted = 2
}

/// `event.timeline_entry`: whether the event has entered its room's timeline, which makes it an input of the
/// relations index (DC 8.1). A state block (a sync `state` section, a snapshot) records state without entering
/// the timeline; any timeline writer (sync timeline, pagination, context, fetch by ID) enters it, also for an
/// event a state block stored first.
package enum TimelineEntry: Int64, PersistedCode, CaseIterable {
    /// Only a state block carried the event.
    case stateOnly = 1
    /// A timeline writer stored the event.
    case entered = 2
}

/// `timeline_sequence.role`: whether a sequence is the room's main order or an island (DC 7.2, 7.5).
package enum SequenceRole: Int64, PersistedCode, CaseIterable {
    /// The one main sequence of the room (partial unique index `timeline_sequence_main`).
    case main = 1
    /// A detached island from `/context` or a focused view.
    case island = 2
}

/// `timeline_item.kind` and `thread_item.kind`: what occupies an order slot (DC 7.2, 8.5).
package enum ItemKind: Int64, PersistedCode, CaseIterable {
    /// An event (`event_nid` present).
    case event = 1
    /// A gap (`gap_id` present).
    case gap = 2
    /// A boundary (`boundary` present; never in `thread_item`).
    case boundary = 3
}

/// `timeline_item.boundary`: a known edge of reachable history (DC 7.2).
package enum TimelineBoundary: Int64, PersistedCode, CaseIterable {
    /// The room's creation: nothing older exists.
    case roomStart = 1
    /// The history visibility limit: older events exist but are not visible to the user.
    case visibilityLimit = 2
}

/// `timeline_gap.cause`: why a gap exists (DC 3.3, 7.3).
package enum GapCause: Int64, PersistedCode, CaseIterable {
    /// A limited sync timeline.
    case limitedSync = 1
    /// Continuity with the stream was lost.
    case continuityLoss = 2
    /// The membership epoch changed.
    case membershipEpoch = 3
    /// The room was bootstrapped with a short timeline.
    case bootstrap = 4
    /// The edge of an island.
    case islandEdge = 5
    /// Evicted pages (DC 16).
    case eviction = 6
    /// The top of the stored history before the room start is known.
    case roomTop = 7
    /// A skipped stretch was suspected from the server's tokens.
    case suspectedSkip = 8
    /// A quarantined room delta (DC 6.9).
    case quarantined = 9
    /// The end of a refetch after an unignore: the stretch below may still lack what the server withheld from the
    /// person while they were ignored (DC 9.9).
    case withheldWhileIgnored = 10
}

/// `timeline_gap.fill` and `thread_gap.fill`: the state of filling a gap (DC 7.4).
package enum GapFill: Int64, PersistedCode, CaseIterable {
    /// No fill running.
    case idle = 1
    /// A fill failed and is retried; `last_failure` names the failure.
    case retrying = 2
    /// The server cannot fill it (history not visible or purged).
    case unavailable = 3
}
