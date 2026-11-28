package import FabricAPI
package import FabricCore
package import FabricStore

/// What the logout journal of one process works with (EI 1.11): the registry and its pending-logout rows, the
/// Keychain, the credential reader, the wipe lease and notification removal that FabricRuntime wires in, the
/// request coordinator and the reachability of its servers, the process signals and the clocks of the server logout's
/// backoff.
///
/// ```swift
/// let parts = JournalParts(
///     registry: registry, logouts: logouts, custodian: custodian,
///     planner: StoreServerLogoutPlanner(custody: custody, custodian: custodian, paths: paths, profile: .agent),
///     leases: coordinator, notifications: NotificationWipeAdapter(), sender: coordinator, signals: signals,
///     paths: paths, time: .system, jitter: .random, reachability: ConnectivityReachability(connectivity: network.connectivity))
/// ```
package struct JournalParts: Sendable {
    /// The account registry, opened with this process's writer role.
    let registry: AccountRegistry
    /// The registry's `pending_server_logout` rows.
    let logouts: PendingServerLogouts
    /// The Keychain gateway: the sealing-key item, the pending-logout item and late answers.
    let custodian: KeyCustodian
    /// Reads the credentials while the store still exists.
    let planner: any ServerLogoutPlanner
    /// This process's `OwnershipCoordinator`, for the wipe lease.
    let leases: any WipeLeaseProvider
    /// FabricRuntime's adapter over FabricNotify's delivered-notification removal.
    let notifications: any NotificationWiping
    /// The request coordinator, for the server logout.
    let sender: any RequestSender
    /// `accountsChanged` wakeups to and from the other process.
    let signals: any ProcessSignals
    /// The data and cache roots.
    let paths: FabricPaths
    /// The clocks of the server logout's backoff.
    let time: TimeSource
    /// The jitter of that backoff.
    let jitter: JournalJitter
    /// Whether the server of an owed logout can be reached: a pause after a failed attempt ends when it can again.
    let reachability: any ServerReachabilitySource

    /// Parts from their values.
    package init(
        registry: AccountRegistry, logouts: PendingServerLogouts, custodian: KeyCustodian, planner: any ServerLogoutPlanner,
        leases: any WipeLeaseProvider, notifications: any NotificationWiping, sender: any RequestSender,
        signals: any ProcessSignals, paths: FabricPaths, time: TimeSource, jitter: JournalJitter,
        reachability: any ServerReachabilitySource = UnfollowedReachability()
    ) {
        self.registry = registry
        self.logouts = logouts
        self.custodian = custodian
        self.planner = planner
        self.leases = leases
        self.notifications = notifications
        self.sender = sender
        self.signals = signals
        self.paths = paths
        self.time = time
        self.jitter = jitter
        self.reachability = reachability
    }

    /// The file deletions of the wipe.
    var wipe: LocalWipe { LocalWipe(paths: paths) }
}

/// The jitter of the server logout's backoff (backbone 4.6).
package enum JournalJitter: Sendable, Equatable {
    /// A fresh random factor per retry (production).
    case random
    /// The full delay every time (tests drive the clock exactly).
    case none

    /// The factor of one retry.
    var factor: Jitter {
        switch self {
        case .random: .random()
        case .none: .none
        }
    }
}

/// Named points where a debug build can be made to stop the journal, as a kill would (backbone 11, DC 20.3):
/// `logout.<case>` in `FABRIC_CRASH_POINTS` or `CrashPoints.arm`. A `fail` rule ends the drive with
/// `JournalProgress.interrupted`, leaving every effect up to the point in place, and a `terminate` rule kills the
/// process.
package enum LogoutCrashPoint: String, Sendable, Hashable, CaseIterable {
    /// `stoppingOwners` posted its signal, before its compare-and-set.
    case afterOwnersSignalled
    /// `savingServerLogout` wrote the Keychain item, before the registry row.
    case afterPendingItemSaved
    /// `savingServerLogout` wrote the registry row, before its compare-and-set.
    case afterPendingRowSaved
    /// `wipingLocal` removed the notifications, before the directory left its place; also the interruption the journal
    /// reports when the wipe's own point, `notify.afterNotificationWipeBeforeDelete`, stopped it at the same moment.
    case afterNotificationsRemoved
    /// `wipingLocal` renamed the account directory to its tombstone.
    case afterDirectoryRetired
    /// `wipingLocal` deleted the tombstone and the caches, before the sealing key.
    case afterRemainsRemoved
    /// `wipingLocal` deleted the sealing-key item, before its compare-and-set.
    case afterSealingKeyDeleted
    /// `serverLogout` got the server's answer, before the item's deletion.
    case afterServerLogoutAnswered
    /// `serverLogout` deleted the item, before the rows' removal.
    case afterPendingItemDeleted

    /// The crash point.
    package var point: CrashPoint {
        CrashPoint("logout." + rawValue)
    }

    /// Whether an armed rule asks the journal to stop here.
    var stops: Bool {
        switch point.reach() {
        case .fail: true
        case .proceed: false
        }
    }
}
