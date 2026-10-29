package import FabricAPI
import FabricCore

/// Per-operation pauses after a 429 (ES 1.3.5, BB-A16, attack R2-PERFORMANCE-13).
///
/// Servers limit joins, invites, messages, receipts, media creation and logins with separate limiters, so a
/// 429 pauses exactly the operation that got it, for the scope (account or anonymous homeserver) that sent
/// it: "join all rooms of this space" answered with 429 on `joinRoom` holds further joins while messages
/// and receipts keep flowing. The pause is `max(current, now + clamp(retryAfter ?? 5 s, 1 s, 1 h))`, so a
/// later, shorter answer never shortens an earlier pause.
struct RateLimitGate: Sendable {
    /// The end of each active pause.
    private var pausedUntil: [PauseKey: ClockReading] = [:]

    /// The shortest pause, so a `Retry-After: 0` never turns into a hot loop.
    static let minimumPause: Duration = .seconds(1)
    /// The pause when the server named no delay (backbone 4.6).
    static let defaultPause: Duration = .seconds(5)
    /// The longest pause honoured (backbone 4.6).
    static let maximumPause: Duration = .seconds(3_600)

    /// Records a 429 for `operation` of `scope` at `now`; returns the instant the pause ends and whether it
    /// started a new pause (for the one log line and signpost per pause, not per request).
    mutating func pause(
        _ operation: OperationID, of scope: RequestScope, retryAfter: Duration?, now: ClockReading
    ) -> PauseRecord {
        let delay = min(max(retryAfter ?? Self.defaultPause, Self.minimumPause), Self.maximumPause)
        let key = PauseKey(scope: scope, operation: operation)
        let current = pausedUntil[key]
        let end = max(current ?? now, now.advanced(by: delay))
        pausedUntil[key] = end
        let novelty: PauseNovelty = (current.map { $0 > now } ?? false) ? .extended : .started
        return PauseRecord(until: end, novelty: novelty)
    }

    /// When the pause of `operation` for `scope` ends, if one is active at `now`; expired pauses are dropped.
    mutating func activePause(of operation: OperationID, for scope: RequestScope, now: ClockReading) -> ClockReading? {
        let key = PauseKey(scope: scope, operation: operation)
        guard let end = pausedUntil[key] else {
            return nil
        }
        guard end > now else {
            pausedUntil[key] = nil
            return nil
        }
        return end
    }
}

/// A pause key: the scope that was limited and the operation it sent.
private struct PauseKey: Hashable {
    /// The account or anonymous homeserver.
    let scope: RequestScope
    /// The limited operation.
    let operation: OperationID
}

/// What recording a 429 did.
struct PauseRecord: Sendable, Equatable {
    /// When the operation may be sent again.
    let until: ClockReading
    /// Whether the 429 began a pause or lengthened one already running.
    let novelty: PauseNovelty
}

/// Whether a 429 began a pause.
enum PauseNovelty: Sendable, Equatable {
    /// No pause was running for the operation.
    case started
    /// A running pause was extended or confirmed.
    case extended
}
