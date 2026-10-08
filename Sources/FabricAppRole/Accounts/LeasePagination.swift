package import FabricAPI
package import FabricCore
package import FabricE2EE
package import FabricPresentation
package import FabricRuntime
internal import FabricStore
package import FabricSync
internal import FabricWork

/// Where a timeline asks for history (DC 7.4, ES 1.8.5): the account's `PaginationController` while this process owns
/// the account. Pages are owner work (they commit through the fenced writer), so a demand made while another process
/// owns answers `failing(.ownershipLost)`; the timeline shows the gap as waiting and asks again at its next scroll,
/// which after the handover reaches this process's own controller.
///
/// The controller of a lease is built from the lease's writer, readers and intent kinds, with DC's settlement and EI's
/// payload eraser as the owner's assembly builds them, and replaced when a new lease begins.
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
    /// The controller of the current lease.
    private var current = LeaseController.none

    /// Pagination of `device`'s account through the leases `coordinator` holds, committing on `time`'s continuous clock.
    package init(device: OwnDevice, coordinator: OwnershipCoordinator, sender: any RequestSender, time: TimeSource) {
        self.device = device
        self.coordinator = coordinator
        self.sender = sender
        self.time = time
    }

    /// Runs `demand` on the current lease's controller.
    package func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        guard let runtime = await coordinator.runtime(of: device.account) else {
            return Self.notOwned(demand)
        }
        return await controller(of: runtime).paginate(demand)
    }

    /// The controller of `runtime`'s lease, built at its first demand.
    private func controller(of runtime: AccountRuntime) -> PaginationController {
        if case .built(let generation, let controller) = current, generation == runtime.generation {
            return controller
        }
        let decryption = DecryptionService(device: device, creator: IntentCreator(kinds: runtime.kinds), sources: .detached)
        let settlement = FetchedEventSettlement(account: device.user, eraser: DecryptionPayloadEraser(decryption: decryption))
        let exchange = PageExchange(
            sender: sender, account: device.account, writer: runtime.writer, settlement: settlement, anomalies: RoomAnomalies(kinds: runtime.kinds),
            time: time)
        let focus = ContextLoader(
            sender: sender, account: device.account, readers: runtime.readers, writer: runtime.writer, settlement: settlement, time: time)
        let controller = PaginationController(exchange: exchange, readers: runtime.readers, focus: focus)
        current = .built(runtime.generation, controller)
        return controller
    }

    /// What a demand answers while another process owns the account.
    private static func notOwned(_ demand: PaginationDemand) -> PaginationResult {
        switch demand {
        case .visibleGap(let gap, _), .notificationGapFill(let gap):
            .failing(gap, .ownershipLost)
        case .unreadGap, .searchBackfill, .focus:
            .nothingToFill
        }
    }
}

/// The controller of one lease.
private enum LeaseController {
    /// None built yet.
    case none
    /// The controller of the lease with this generation.
    case built(OwnershipGeneration, PaginationController)
}
