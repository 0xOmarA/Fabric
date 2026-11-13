package import FabricCore

/// When the stored access token is refreshed ahead of its expiry (EI 1.10, attacks R1-B11, R1-P12,
/// R2-PERFORMANCE-06): persisted as `credentials.refresh_due_at` and `expires_at`, both on the homeserver's
/// clock, so whichever process owns the account next can act on it.
///
/// A token whose answer stated no lifetime has no schedule and is refreshed only at its first rejection, after the
/// stable-path hold. An answer without a readable `Date` is no such case: the account's clock then reads the Mac's as a
/// stand-in (`ServerClockEstimate`), so the token is scheduled as issued when its answer arrived; only a clock that can
/// stand in for nothing (a test's) leaves the issue instant unknown.
///
/// ```swift
/// switch TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt) {
/// case .reactiveOnly: break
/// case .scheduled(let schedule): timer.wake(at: schedule.dueAt)
/// }
/// ```
package enum TokenSchedule: Sendable, Equatable {
    /// No proactive refresh: the token is refreshed when a request is rejected.
    case reactiveOnly
    /// Refresh at half the lifetime; the token expires at the end of it.
    case scheduled(RefreshSchedule)

    /// The schedule of a token issued at `issuedAt` for `lifetime`: due at half the lifetime, expiring at its
    /// end (EI 1.10 step 3).
    package init(lifetime: TokenLifetime, issuedAt: Knowledge<ServerInstant>) {
        switch (lifetime, issuedAt) {
        case (.limited(let duration), .known(let issued)):
            self = .scheduled(RefreshSchedule(dueAt: issued.advanced(by: duration / 2), expiresAt: issued.advanced(by: duration)))
        case (.unstated, _), (.limited, .confirmedAbsent), (.limited, .unknown), (.limited, .unavailable):
            self = .reactiveOnly
        }
    }

    /// The schedule read back from the two columns, which are `NULL` together (the table's `CHECK`).
    init(dueAtMilliseconds: Int64?, expiresAtMilliseconds: Int64?) {
        switch (dueAtMilliseconds, expiresAtMilliseconds) {
        case (.some(let due), .some(let expires)):
            self = .scheduled(
                RefreshSchedule(dueAt: ServerInstant(milliseconds: due), expiresAt: ServerInstant(milliseconds: expires)))
        case (.none, _), (_, .none):
            self = .reactiveOnly
        }
    }

    /// `refresh_due_at`, `NULL` without a schedule.
    var dueAtColumn: Int64? {
        switch self {
        case .reactiveOnly: nil
        case .scheduled(let schedule): schedule.dueAt.milliseconds
        }
    }

    /// `expires_at`, `NULL` without a schedule.
    var expiresAtColumn: Int64? {
        switch self {
        case .reactiveOnly: nil
        case .scheduled(let schedule): schedule.expiresAt.milliseconds
        }
    }
}

/// The two instants of a scheduled token, on the homeserver's clock.
package struct RefreshSchedule: Sendable, Equatable {
    /// Issue time plus half the lifetime: the proactive refresh happens at the first quiet moment after it.
    package let dueAt: ServerInstant
    /// Issue time plus the lifetime: past it, the owner refreshes before any other request.
    package let expiresAt: ServerInstant

    /// A schedule of the given instants.
    package init(dueAt: ServerInstant, expiresAt: ServerInstant) {
        self.dueAt = dueAt
        self.expiresAt = expiresAt
    }

    /// Where the token stands at the homeserver time `now`.
    package func phase(at now: ServerInstant) -> SchedulePhase {
        if now >= expiresAt {
            return .expired
        }
        if now >= dueAt {
            return .due
        }
        return .notYetDue(remaining: now.duration(to: dueAt))
    }
}

/// Where a scheduled token stands at one homeserver instant.
package enum SchedulePhase: Sendable, Equatable {
    /// Before half the lifetime; due after `remaining` more homeserver time.
    case notYetDue(remaining: Duration)
    /// Past half the lifetime: refresh at the next quiet moment.
    case due
    /// Past the whole lifetime: a request with this token is certain to be rejected.
    case expired
}
