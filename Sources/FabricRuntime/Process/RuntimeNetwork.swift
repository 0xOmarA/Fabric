package import FabricAPI
package import FabricCore
package import FabricNet
package import FabricSync

/// The process's network as the runtime uses it (ES 1.3): the one request coordinator's sender and transfers, its
/// received-byte board (backbone 6.4: bytes are liveness), the controls the runtime drives (network epochs from
/// `SystemEvents`, the yield's cancellation of byte-less `/sync`, the attempt reset at acquisition), and its
/// connectivity of each homeserver, which each lease's stream freshness follows (ES 1.3.7, CR-W13-169), and its network
/// epochs, which a call follows to restart ICE.
package struct RuntimeNetwork: Sendable {
    /// Requests.
    package let sender: any RequestSender
    /// Uploads and downloads.
    package let transfers: any TransferSender
    /// Received bytes per request trace.
    package let bytes: any ResponseByteSource
    /// What the runtime drives.
    package let control: any NetworkControl
    /// Whether requests reach each homeserver.
    package let connectivity: any ConnectivitySource
    /// The network epochs: each wake, network restored and change of primary interface.
    package let changes: any NetworkChangeSource

    /// A network from its parts; nothing reports connectivity or a network change unless the caller names a source
    /// (runtime tests of other parts, whose doubles answer or stay silent and never stand for a lost server).
    package init(
        sender: any RequestSender, transfers: any TransferSender, bytes: any ResponseByteSource, control: any NetworkControl,
        connectivity: any ConnectivitySource = UnreportedConnectivity(), changes: any NetworkChangeSource = UnreportedNetworkChanges()
    ) {
        self.sender = sender
        self.transfers = transfers
        self.bytes = bytes
        self.control = control
        self.connectivity = connectivity
        self.changes = changes
    }

    /// The network of one `RequestCoordinator`.
    package init(coordinator: RequestCoordinator) {
        let network = CoordinatorNetwork(coordinator: coordinator)
        self.init(
            sender: coordinator, transfers: coordinator, bytes: network, control: network, connectivity: network, changes: network)
    }
}

/// The network epochs of the process's one request coordinator (ES 1.3.7): the same wakes, restored paths and primary
/// interface changes the requests and the sync loop follow, so a part that reacts to a network change itself (a call's
/// ICE restart) needs no monitor of its own.
package protocol NetworkChangeSource: Sendable {
    /// Each epoch advance from now on; a tracked stream (backbone 3.7) that ends with the source.
    func epochAdvances() -> TrackedStream<EpochAdvance>
}

/// No network change is reported: the stream ends at once.
package struct UnreportedNetworkChanges: NetworkChangeSource {
    /// The source.
    package init() {}

    /// A stream that has already ended.
    package func epochAdvances() -> TrackedStream<EpochAdvance> {
        let pair = TrackedStream<EpochAdvance>.makeStream()
        pair.continuation.finish()
        return pair.stream
    }
}

/// The coordinator's connectivity of each homeserver as the runtime follows it (ES 1.3.7): `serverUnreachable` after two
/// consecutive connection-level failures of its requests while the path is satisfied, `online` at any HTTP answer.
/// Each lease's `AccountFreshness` shows an unreachable homeserver as `offline` (CR-W13-169).
package protocol ConnectivitySource: Sendable {
    /// Hands `homeserver`'s connectivity now, then each change of it, to `receive` until the calling task is cancelled.
    func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Connectivity) -> Void) async
}

/// No connectivity is reported: the network of runtime tests whose doubles never stand for an unreachable server.
package struct UnreportedConnectivity: ConnectivitySource {
    /// The source.
    package init() {}

    /// Reports nothing and returns at once.
    package func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Connectivity) -> Void) async {}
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
    /// Returns `true` once none of `account`'s own foreground requests is waiting or on the wire (the history fetch's
    /// step-aside, `docs/research/search-coverage.md` 2.2), `false` when the calling task is cancelled first.
    func untilForegroundQuiet(of account: AccountKey) async -> Bool
}

extension NetworkControl {
    /// A control without a coordinator is always quiet.
    package func untilForegroundQuiet(of account: AccountKey) async -> Bool {
        !Task.isCancelled
    }
}

/// `RequestCoordinator` as the runtime's network control, byte source and connectivity source.
package struct CoordinatorNetwork: NetworkControl, ResponseByteSource, ConnectivitySource, NetworkChangeSource {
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

    /// The coordinator's foreground requests of `account`.
    package func untilForegroundQuiet(of account: AccountKey) async -> Bool {
        await coordinator.untilForegroundQuiet(.account(account))
    }

    /// The coordinator's epoch advances.
    package func epochAdvances() -> TrackedStream<EpochAdvance> {
        coordinator.epochAdvances()
    }

    /// Whether the coordinator's request carrying `trace` has received its head or body bytes.
    package func hasResponseBytes(of trace: TraceID) async -> Bool {
        await coordinator.hasResponseBytes(trace: trace)
    }

    /// Hands `homeserver`'s connectivity now, then each change of it, to `receive`. It subscribes before it reads the
    /// state now, so no change between the two is lost (a change seen twice is no change to the receiver). The changes
    /// are a tracked stream (backbone 3.7), so the loop parks as a tracked wait.
    package func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Connectivity) -> Void) async {
        let changes = coordinator.connectivityChanges()
        receive(await coordinator.connectivity(of: homeserver))
        for await change in changes where change.homeserver == homeserver {
            receive(change.connectivity)
        }
    }

    /// Hands the running totals of the request carrying `trace`, from the coordinator's progress board, to `receive`
    /// until the board ends them or the calling task is cancelled.
    package func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {
        for await received in coordinator.progress.receivedBytes(of: trace) {
            receive(received.total)
        }
    }
}
