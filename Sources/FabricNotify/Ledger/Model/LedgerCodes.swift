package import FabricStore

// The persisted codes of the `notify` module (PN 1.7.1). Each enum is the one decoder of its column:
// `RowCursor.code(_:_:)` turns an unknown code into `corruptRow(.unknownCode)`, never into a default
// (backbone 5.2). Codes are append-only.

/// What a candidate's subject is (`notify_candidate.source`).
package enum CandidateSource: Int64, PersistedCode, CaseIterable, Sendable {
    /// A timeline event first placed in main after the horizon; the subject is the event's nid.
    case timeline = 1
    /// The user's own transition into `invite`; the subject is the room's membership epoch of that invite, which
    /// every transition into `invite` moves (DC 9.1), because a stripped invite event has no event ID to intern.
    case invite = 2
}

/// Which writer first placed the event in main (`notify_candidate.placement`; diagnostic only, never decides
/// eligibility, PN 1.7.3).
package enum PlacementSource: Int64, PersistedCode, CaseIterable, Sendable {
    /// A sync segment.
    case stream = 1
    /// A notification gap-fill page.
    case notificationGapFill = 2
    /// Any other pagination page.
    case pagination = 3
    /// A bootstrap chunk or another job.
    case bootstrap = 4
    /// An island folded into main.
    case islandMerge = 5
}

/// Why a room's horizon is where it is (`notify_horizon.cause`).
package enum HorizonCause: Int64, PersistedCode, CaseIterable, Sendable {
    /// First seen in the skeleton of a new store: nothing that existed at login notifies.
    case initialLogin = 1
    /// First seen in a skeleton after a continuity loss: only the newest event can notify.
    case firstSeenAfterContinuityLoss = 2
    /// Set at the own transition into `joined`, raised at the placed own join event.
    case joined = 3
    /// Moved past an evicted range (DC 16).
    case eviction = 4
}

/// The ordering lane of a presented row (`notify_presented.lane`): rings never wait behind messages.
package enum PresentLane: Int64, PersistedCode, CaseIterable, Sendable {
    /// Messages, summaries, alerts, invites, missed calls.
    case messages = 1
    /// Rings and call-waiting alerts.
    case ringing = 2
}

/// What the operating system should show for one identifier (`notify_presented.state`, PN 1.8.2).
package enum PresentedState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Decided; the reconciler has not given the OS this revision.
    case pending = 1
    /// The OS holds this revision.
    case delivered = 2
    /// Should no longer be shown.
    case withdrawn = 3
    /// The user removed it; never shown again.
    case dismissed = 4
    /// Never shown: posting was not allowed or the presenter refused it.
    case rejected = 5
}

/// Why a presented row was rejected (`notify_presented.reason`).
package enum RejectReason: Int64, PersistedCode, CaseIterable, Sendable {
    /// The notification permission did not allow posting for 120 s (PN 1.8.1).
    case notAuthorized = 1
    /// The presenter refused the request as invalid.
    case presenterRejected = 2
}

/// The kind of a notification that is not a room event (`notify_alert.kind`, PN 1.7.3).
package enum AlertKind: Int64, PersistedCode, CaseIterable, Sendable {
    /// Another own device, or a user in a room, asks to verify.
    case verificationRequest = 1
    /// A message sent from a notification response parked or failed.
    case responseNotSent = 2
    /// A room's delta was quarantined.
    case quarantinedActivity = 3
}

/// Where one alert generation stands (`notify_alert.state`).
package enum AlertState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Presented (or pending presentation).
    case shown = 1
    /// Withdrawn by its rule or rejected.
    case withdrawn = 2
    /// The user removed it (reported by the reconciler).
    case dismissed = 3
}

/// Where a room's current summary generation stands (`notify_summary.state`).
package enum SummaryState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Presented (or pending presentation); new summarised candidates join it.
    case shown = 1
    /// Withdrawn (every candidate covered) or rejected; the next summarised candidate starts a new generation.
    case withdrawn = 2
    /// The user removed it; the next summarised candidate starts a new generation.
    case dismissed = 3
}

/// Whether a summary says "More messages" (`notify_summary.more`, PN 1.7.7 rule 6).
package enum MoreMessages: Int64, PersistedCode, CaseIterable, Sendable {
    /// Nothing more.
    case none = 1
    /// A gap the fill could not finish may hold more.
    case unfilledGap = 2
}

/// Whether an episode's response is still applying (`notify_episode.response`).
package enum EpisodeResponse: Int64, PersistedCode, CaseIterable, Sendable {
    /// The final segment is pending.
    case applying = 1
    /// The final segment committed.
    case applied = 2
}

/// Whether an episode's one catch-up sound is spent (`notify_episode.sound`).
package enum EpisodeSound: Int64, PersistedCode, CaseIterable, Sendable {
    /// Not yet.
    case unused = 1
    /// A present of the episode sounded.
    case used = 2
}

/// How a ring's end is known (`notify_ring.end_basis`).
package enum RingEndBasis: Int64, PersistedCode, CaseIterable, Sendable {
    /// `ends_at` is on the homeserver's clock.
    case homeserverClock = 1
    /// The homeserver's clock was not known: the ring ends at the next owner's first check.
    case unknown = 2
}

/// Where a ring stands (`notify_ring.state`).
package enum RingState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Ringing.
    case ringing = 1
    /// A silent call-waiting alert.
    case waiting = 2
    /// Ended with an outcome.
    case ended = 3
}

/// "Notifications on this Mac" (`notify_prefs.device_delivery`, PN 1.12).
package enum DeviceDelivery: Int64, PersistedCode, CaseIterable, Sendable {
    /// On.
    case on = 1
    /// Off: candidates are suppressed (`deviceDeliveryOff`), counts unaffected.
    case off = 2
}

/// How much a notification shows (`notify_prefs.privacy`, PN 1.7.10).
package enum NotificationPrivacy: Int64, PersistedCode, CaseIterable, Sendable {
    /// Room, sender and preview.
    case full = 1
    /// Room and sender, "New message".
    case senderOnly = 2
    /// "Fabric", "New activity".
    case hidden = 3
}

/// Which receipt type Fabric sends (`notify_prefs.receipt_visibility`, PN 1.11.3).
package enum ReceiptVisibility: Int64, PersistedCode, CaseIterable, Sendable {
    /// `m.read`.
    case publicReceipt = 1
    /// `m.read.private`.
    case privateReceipt = 2
}

/// Whether a candidate's clamped age is known (`notify_candidate.age_known`).
enum AgeKnowledge: Int64, PersistedCode, CaseIterable, Sendable {
    /// `age_ms` holds it.
    case known = 1
    /// The server did not report it.
    case notReportedByServer = 2
}

/// Which timeline a candidate belongs to (`notify_candidate.thread_kind`).
enum ThreadKind: Int64, PersistedCode, CaseIterable, Sendable {
    /// The main timeline (thread roots belong to main).
    case main = 1
    /// A thread; `thread_root_nid` names the root.
    case thread = 2
}
