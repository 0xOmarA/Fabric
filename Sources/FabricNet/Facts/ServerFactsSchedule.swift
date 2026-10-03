package import FabricCore

/// When the server facts are refreshed (ES 1.2.5): on ownership acquisition; on wake when the last refresh is
/// older than 1 hour of awake time; in the app every 6 hours of awake time; in the agent never on a timer,
/// because an idle agent makes no request but its long poll (backbone 9.1, ES-B12).
package enum ServerFactsSchedule {
    /// The awake time after which a wake refreshes.
    package static let wakeStaleness: Duration = .seconds(3_600)
    /// The app's periodic refresh interval in awake time.
    package static let appPeriod: Duration = .seconds(21_600)

    /// Whether `trigger` in a process of `role` refreshes now.
    package static func decide(_ trigger: ServerFactsTrigger, role: LaunchRole) -> ServerFactsDecision {
        switch (trigger, role) {
        case (.ownershipAcquired, _):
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
}

/// The schedule's answer.
package enum ServerFactsDecision: Sendable, Equatable {
    /// Run the job now.
    case refreshNow
    /// Not yet.
    case notDue
}
