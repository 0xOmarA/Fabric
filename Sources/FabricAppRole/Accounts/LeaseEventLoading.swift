package import FabricAPI
package import FabricCore
internal import FabricPresentation
package import FabricRuntime
package import FabricSync

/// Where the window's views fetch events by ID (DC 8.6, 8.8): a reply's target, a thread's root. The account runtime's
/// `EventLoader` answers while this process owns the account. A fetch is owner work (the event and the outcome are
/// committed through the fenced writer), so a fetch asked while another process owns answers
/// `unavailable(.ownershipLost)` and stores nothing; the view keeps its placeholder and asks again at its next frame,
/// which after the handover reaches this process's own loader.
///
/// The loader of a lease is the runtime's (`AccountRuntime.eventLoader`): the lease's readers and writer, with DC's
/// settlement decrypting through the lease's own decryption service, so a fetched encrypted event is classified and
/// asks for its key as sync's would (EI 1.20, 1.22). It is built at the lease's first fetch and kept by the lease
/// (`AccountRuntime.leaseScoped`), so every view shares its single flight and request slots and it never holds the
/// writer of a lease that ended (PN 1.15).
///
/// ```swift
/// let events = LeaseEventLoading(account: key, coordinator: runtime.coordinator, sender: environment.network.sender, time: environment.time)
/// let context = TimelineContext(..., pagination: pagination, events: events, ...)
/// ```
package struct LeaseEventLoading: EventFetching {
    /// The account.
    private let account: AccountKey
    /// The ownership coordinator, for the lease.
    private let coordinator: OwnershipCoordinator
    /// The process's request sender.
    private let sender: any RequestSender
    /// The process's clocks: the loader's commits and retry instants (backbone 3.7).
    private let time: TimeSource

    /// Fetches of `account` through the leases `coordinator` holds, committing on `time`'s continuous clock.
    package init(account: AccountKey, coordinator: OwnershipCoordinator, sender: any RequestSender, time: TimeSource) {
        self.account = account
        self.coordinator = coordinator
        self.sender = sender
        self.time = time
    }

    /// Loads `event` of `room` through the current lease's loader.
    package func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        await load(event, in: room, waitsForRetry: false)
    }

    /// Repeats the read through the current lease, respecting the event loader's backoff for this ID.
    package func retry(_ event: EventId, in room: RoomId) async -> EventLoad {
        await load(event, in: room, waitsForRetry: true)
    }

    /// Keeps the link between this account's active lease and the requested event.
    private func load(_ event: EventId, in room: RoomId, waitsForRetry: Bool) async -> EventLoad {
        guard let runtime = await coordinator.runtime(of: account),
            case .current(let loader) = runtime.leaseScoped(EventLoader.self, build: { runtime.eventLoader(sender: sender, time: time) })
        else {
            return .unavailable(.ownershipLost)
        }
        return await loader.load(event, in: room, trace: .random(), waitsForRetry: waitsForRetry)
    }
}
