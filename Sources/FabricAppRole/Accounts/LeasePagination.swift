package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricPresentation
package import FabricRuntime
package import FabricSync

/// Where a timeline asks for history (DC 7.4, ES 1.8.5): the account's `PaginationController` while this process owns
/// the account. Pages are owner work (they commit through the fenced writer), so a demand made while another process
/// owns answers `failing(.ownershipLost)`; the timeline shows the gap as waiting and asks again at its next scroll,
/// which after the handover reaches this process's own controller. A demand no scroll repeats answers the same
/// failure in its own shape (a focus `unavailable(.ownershipLost)`, a jump to date likewise, a thread's first open
/// `threadNotStarted(.ownershipLost)`), and the model waits on `untilOwned()`, which returns when the coordinator
/// reports this process owning the account, and asks once more (ES 1.3.7).
///
/// The controller of a lease is the runtime's (`AccountRuntime.paginationController`): the lease's writer, readers and
/// intent kinds, with DC's settlement decrypting through the lease's own decryption service and its owner sources, so a
/// page the app fetches classifies and requests keys for undecryptable events as sync does (EI 1.20, 1.22). It is
/// built at the lease's first demand. The lease keeps it (`AccountRuntime.leaseScoped`), not this actor, so it goes
/// when the lease's teardown begins and never holds the writer of a lease that ended (PN 1.15); a demand made from
/// then on answers as if another process owned.
///
/// ```swift
/// let pagination = LeasePagination(device: own, coordinator: runtime.coordinator, sender: environment.network.sender, time: environment.time)
/// let context = TimelineContext(..., pagination: pagination, ...)
/// ```
package actor LeasePagination: PaginationRequesting {
    /// The account and its device.
    private let device: OwnDevice
    /// The ownership coordinator, for the lease.
    private let coordinator: OwnershipCoordinator
    /// The process's request sender.
    private let sender: any RequestSender
    /// The process's clocks: the controller's commits and retry instants (backbone 3.7).
    private let time: TimeSource

    /// Pagination of `device`'s account through the leases `coordinator` holds, committing on `time`'s continuous clock.
    package init(device: OwnDevice, coordinator: OwnershipCoordinator, sender: any RequestSender, time: TimeSource) {
        self.device = device
        self.coordinator = coordinator
        self.sender = sender
        self.time = time
    }

    /// Runs `demand` on the current lease's controller.
    package func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        guard let runtime = await coordinator.runtime(of: device.account),
            case .current(let controller) = runtime.leaseScoped(PaginationController.self, build: { runtime.paginationController(sender: sender, time: time) })
        else {
            return Self.notOwned(demand)
        }
        return await controller.paginate(demand)
    }

    /// Forgets `gap`'s retry instant in the current lease's controller; with no lease there is none to forget.
    package func retryNow(_ gap: HistoryGap) async {
        guard let runtime = await coordinator.runtime(of: device.account),
            case .current(let controller) = runtime.leaseScoped(PaginationController.self, build: { runtime.paginationController(sender: sender, time: time) })
        else {
            return
        }
        await PaginationSource(controller).retryNow(gap)
    }

    /// Returns once this process owns the account: at once when the coordinator's state is `owning`, otherwise at the
    /// first change to `owning` (the coordinator sets the runtime before it publishes that change). The state, not the
    /// runtime, decides: a runtime whose lease is tearing down is still held by the coordinator until its teardown ends,
    /// but its demands answer as if another process owned, so a wait that took it for ownership would ask again at once,
    /// and again at every answer, until the teardown ended.
    package func untilOwned() async {
        let changes = coordinator.stateChanges()
        if case .owning = await coordinator.state(of: device.account) {
            return
        }
        for await change in changes where change.account == device.account {
            if case .owning = change.state {
                return
            }
        }
    }

    /// What a demand answers while another process owns the account.
    private static func notOwned(_ demand: PaginationDemand) -> PaginationResult {
        switch demand {
        case .visibleGap(let gap, _), .visibleGapReadingDown(let gap, _), .notificationGapFill(let gap):
            .failing(gap, .ownershipLost)
        case .threadGap(let gap, _):
            .threadFailing(gap, .ownershipLost)
        case .focus:
            .focused(.unavailable(.ownershipLost))
        case .focusDate:
            .focusedDate(.unavailable(.ownershipLost))
        case .threadStart, .threadHistory, .localThreadHistory:
            .threadNotStarted(.ownershipLost)
        case .unreadGap, .searchBackfill, .historyFetch:
            .nothingToFill
        }
    }
}
