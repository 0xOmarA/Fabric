package import FabricAPI
package import FabricCore
package import FabricNet
package import FabricSync

/// The process's network as the runtime uses it (ES 1.3): the one request coordinator's sender and transfers, its
/// received-byte board (backbone 6.4: bytes are liveness), and the controls the runtime drives (network epochs from
/// `SystemEvents`, the yield's cancellation of byte-less `/sync`, the attempt reset at acquisition).
package struct RuntimeNetwork: Sendable {
    /// Requests.
    package let sender: any RequestSender
    /// Uploads and downloads.
    package let transfers: any TransferSender
    /// Received bytes per request trace.
    package let bytes: any ResponseByteSource
    /// What the runtime drives.
    package let control: any NetworkControl

    /// A network from its parts.
    package init(sender: any RequestSender, transfers: any TransferSender, bytes: any ResponseByteSource, control: any NetworkControl) {
        self.sender = sender
        self.transfers = transfers
        self.bytes = bytes
        self.control = control
    }

    /// The network of one `RequestCoordinator`.
    package init(coordinator: RequestCoordinator) {
        let network = CoordinatorNetwork(coordinator: coordinator)
        self.init(sender: coordinator, transfers: coordinator, bytes: network, control: network)
    }
}

/// What the runtime drives in the coordinator.
package protocol NetworkControl: Sendable {
    /// Follows the machine's network (wakes and path changes) until `observations` ends (ES 1.3.7).
    func follow(_ observations: TrackedStream<NetworkObservation>) async
    /// Cancels every `/sync` request of `account` that has received no response byte; a response receiving bytes is
    /// left to finish (backbone 3.3). Returns how many were cancelled.
    func cancelByteLessSync(of account: AccountKey) async -> Int
    /// This process became an owner: retry attempts reset, at most once per 60 s (backbone 4.6).
    func ownershipAcquired() async
}

/// `RequestCoordinator` as the runtime's network control and byte source.
package struct CoordinatorNetwork: NetworkControl, ResponseByteSource {
    /// The coordinator.
    private let coordinator: RequestCoordinator

    /// The control of `coordinator`.
    package init(coordinator: RequestCoordinator) {
        self.coordinator = coordinator
    }

    /// Feeds the coordinator's epoch logic.
    package func follow(_ observations: TrackedStream<NetworkObservation>) async {
        await coordinator.follow(observations)
    }

    /// Cancels the byte-less requests of the sync rate class.
    package func cancelByteLessSync(of account: AccountKey) async -> Int {
        await coordinator.cancelRequestsWithoutResponseBytes(of: account, in: .sync)
    }

    /// Resets attempts.
    package func ownershipAcquired() async {
        await coordinator.ownershipAcquired()
    }

    /// Whether the coordinator's request carrying `trace` has received its head or body bytes.
    package func hasResponseBytes(of trace: TraceID) async -> Bool {
        await coordinator.hasResponseBytes(trace: trace)
    }

    /// Hands the running totals of the request carrying `trace`, from the coordinator's progress board, to `receive`
    /// until the board ends them or the calling task is cancelled.
    package func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {
        for await received in coordinator.progress.receivedBytes(of: trace) {
            receive(received.total)
        }
    }
}
