package import FabricCore
package import FabricSync
internal import Synchronization

/// Typing and presence of one account for the rest of the process (DC 6.4 "Ephemeral", ES 3.2 presence row): a
/// read-only relay over the `EphemeralState` of whichever lease this process holds for the account.
///
/// Each lease makes one `EphemeralState` when its owner parts are built and keeps it for the whole lease, handing it to
/// every supervised sync run, so a watchdog restart of the sync loop keeps what earlier responses reported. The relay
/// lives as long as the process: observers subscribe once (a room's typing line, the sidebar, the Details header) and
/// keep working across handovers. When the lease ends the relay goes empty, not stale, and wakes its observers: typing
/// and presence another process receives never reach this one.
///
/// ```swift
/// let ephemeral = environment.ephemeral.relay(for: key)
/// for await _ in ephemeral.changes() { show(ephemeral.snapshot().typing[room] ?? []) }
/// ```
package final class AccountEphemeral: EphemeralReading {
    /// The lease's state, while a lease runs.
    private let current = Mutex(EphemeralLease.none)
    /// The observers, woken by every lease's changes and by each lease's start and end.
    private let wakes = EphemeralWakes()

    /// A relay with no lease.
    init() {}

    /// The running lease's maps, or empty maps between leases.
    package func snapshot() -> EphemeralMaps {
        switch current.withLock({ $0 }) {
        case .running(let state): state.snapshot()
        case .none: EphemeralMaps()
        }
    }

    /// A stream of the caller's own, woken after each batch of changes and when a lease starts or ends.
    package func changes() -> TrackedStream<Void> {
        wakes.subscribe()
    }

    /// The number of live observers (tests count them exactly).
    package var observerCount: Int {
        wakes.subscriberCount
    }

    /// The state of a lease that starts now; it replaces any earlier one.
    func beginLease() -> EphemeralState {
        let state = EphemeralState(wakes: wakes)
        current.withLock { $0 = .running(state) }
        wakes.publish()
        return state
    }

    /// Ends `state`'s lease: the relay goes empty unless a later lease already replaced it, and the state's maps are
    /// cleared, so a reader still holding it sees nothing stale either.
    func endLease(_ state: EphemeralState) {
        current.withLock { lease in
            if case .running(let running) = lease, running === state {
                lease = .none
            }
        }
        state.clear()
    }
}

/// Whether a lease's state is attached.
private enum EphemeralLease: Sendable {
    /// No lease runs in this process.
    case none
    /// This lease's state.
    case running(EphemeralState)
}

/// The relays of every account of the process, made at first use: one per environment, shared by every copy, so the
/// app's views and each lease's owner parts meet at the same relay.
package final class EphemeralRelays: Sendable {
    /// The relays by account.
    private let relays = Mutex<[AccountKey: AccountEphemeral]>([:])

    /// No relays yet.
    package init() {}

    /// `account`'s relay.
    package func relay(for account: AccountKey) -> AccountEphemeral {
        relays.withLock { relays in
            if let existing = relays[account] {
                return existing
            }
            let made = AccountEphemeral()
            relays[account] = made
            return made
        }
    }
}

/// Whether a lease reads presence on demand.
package enum PresenceReadStanding: Sendable {
    /// A member's lease: the reads.
    case composed(PresenceReads)
    /// A guest's lease: presence is not offered (owner decision 13, PN 10).
    case notOffered
}

/// On-demand presence reads of one account through whichever lease this process holds (W14.8's Details header and
/// member rows): the read goes to the lease's `PresenceReads` and its answer shows through the account's
/// `AccountEphemeral`; without a lease here, or for a guest, nothing is read.
///
/// ```swift
/// let presence = AccountPresenceReads(account: key, coordinator: coordinator)
/// _ = await presence.refresh(alice)
/// ```
package struct AccountPresenceReads: Sendable {
    /// The account.
    private let account: AccountKey
    /// The process's ownership coordinator, for the lease.
    private let coordinator: OwnershipCoordinator

    /// Reads of `account` through the leases `coordinator` holds.
    package init(account: AccountKey, coordinator: OwnershipCoordinator) {
        self.account = account
        self.coordinator = coordinator
    }

    /// Reads `user`'s presence through the current lease, joining a read of theirs under way unless `joining` asks anew.
    package func refresh(_ user: UserId, joining: PresenceReadJoining = .joiningAnyUnderWay) async -> AccountPresenceRead {
        guard let runtime = await coordinator.runtime(of: account) else {
            return .notOwnedHere
        }
        switch runtime.presenceReads {
        case .composed(let reads): return .read(await reads.refresh(user, joining: joining))
        case .notOffered: return .notOffered
        }
    }
}

/// How an account's on-demand presence read ended.
package enum AccountPresenceRead: Sendable, Equatable {
    /// The lease read it.
    case read(PresenceReadOutcome)
    /// Another process owns the account now; nothing was read.
    case notOwnedHere
    /// The account is a guest's, which does not use presence.
    case notOffered
}
