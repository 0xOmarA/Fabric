package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricPresentation
package import FabricRuntime
internal import FabricSync

/// Where the threads panel asks for a room's thread list (DC 8.5, threads_list.yaml): the account's `ThreadLoader`
/// while this process owns the account. A page commits through the fenced writer, so it is owner work: a request made
/// while another process owns answers `notOwned`, and the panel shows the threads the store holds.
///
/// The loader of a lease is the runtime's (`AccountRuntime.threadLoader`), decrypting through the lease's own
/// decryption service. It is built at the lease's first request and kept by the lease (`AccountRuntime.leaseScoped`),
/// not by this actor, so it goes when the lease's teardown begins (PN 1.15), as `LeasePagination`'s controller does.
///
/// ```swift
/// let threads = LeaseThreads(device: own, coordinator: runtime.coordinator, sender: environment.network.sender, time: environment.time)
/// let model = ThreadListModel(room: room, own: own, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, history: threads,
///     events: events, clock: time.continuous)
/// ```
package actor LeaseThreads: ThreadHistoryRequesting {
    /// The account and its device.
    private let device: OwnDevice
    /// The ownership coordinator, for the lease.
    private let coordinator: OwnershipCoordinator
    /// The process's request sender.
    private let sender: any RequestSender
    /// The process's clocks: the loader's commits (backbone 3.7).
    private let time: TimeSource

    /// Thread lists of `device`'s account through the leases `coordinator` holds, committing on `time`'s continuous
    /// clock.
    package init(device: OwnDevice, coordinator: OwnershipCoordinator, sender: any RequestSender, time: TimeSource) {
        self.device = device
        self.coordinator = coordinator
        self.sender = sender
        self.time = time
    }

    /// Fetches and stores one page of `room`'s thread list on the current lease's loader.
    package func threadList(of room: RoomId, from token: PaginationToken?) async -> ThreadHistoryResult {
        guard let runtime = await coordinator.runtime(of: device.account),
            case .current(let loader) = runtime.leaseScoped(ThreadLoader.self, build: { runtime.threadLoader(sender: sender, time: time) })
        else {
            return .notOwned
        }
        do {
            return .stored(try await loader.threadList(of: room, from: token, trace: .random()))
        } catch {
            return .failed(error)
        }
    }
}
