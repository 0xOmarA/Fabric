package import FabricCore

/// When the server facts are refreshed (ES 1.2.5): on ownership acquisition; on wake when the last refresh is
/// older than 1 hour of awake time; in the app every 6 hours of awake time; in the agent never on a timer,
/// because an idle agent makes no request but its long poll (backbone 9.1, ES-B12).
///
/// A refresh that left a fact unknown because its read failed for a reason that may pass (`FactsSettlement`) is
/// followed, in either role, by another after `retryDelay`: 2 s, 4 s, 8 s and so on, doubling, capped at 600 s, until a
/// refresh settles every fact. So a server unreachable at launch is asked again within seconds, never more often than
/// that pace, and a server that stays unreachable is asked at most once every 10 minutes of awake time.
package enum ServerFactsSchedule {
    /// The awake time after which a wake refreshes.
    package static let wakeStaleness: Duration = .seconds(3_600)
    /// The app's periodic refresh interval in awake time.
    package static let appPeriod: Duration = .seconds(21_600)

    /// The awake time between the `failed`-th refresh in a row that left a fact unknown and the next: the best-effort
    /// backoff without jitter, `min(600 s, 2^failed s)`.
    package static func retryDelay(afterFailedRefreshes failed: RetryAttempt) -> Duration {
        RetryPolicy.backoff(profile: .bestEffort, attempt: failed, jitter: .none)
    }

    /// Whether `trigger` in a process of `role` refreshes now.
    package static func decide(_ trigger: ServerFactsTrigger, role: LaunchRole) -> ServerFactsDecision {
        switch (trigger, role) {
        case (.ownershipAcquired, _), (.retryDue, _):
            .refreshNow
        case (.wake(let awake), _):
            awake >= wakeStaleness ? .refreshNow : .notDue
        case (.periodic(let awake), .app):
            awake >= appPeriod ? .refreshNow : .notDue
        case (.periodic, .agent):
            .notDue
        }
    }
}

/// What asks for a refresh, with the awake time since the last one.
package enum ServerFactsTrigger: Sendable, Equatable {
    /// This process became the account's owner.
    case ownershipAcquired
    /// The Mac woke; the awake time since the last refresh.
    case wake(awakeSinceRefresh: Duration)
    /// The app's timer; the awake time since the last refresh.
    case periodic(awakeSinceRefresh: Duration)
    /// The last refresh left a fact unknown after a passing failure, and its `retryDelay` has passed.
    case retryDue
}

/// The schedule's answer.
package enum ServerFactsDecision: Sendable, Equatable {
    /// Run the job now.
    case refreshNow
    /// Not yet.
    case notDue
}
