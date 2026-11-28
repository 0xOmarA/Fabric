package import FabricAPI
package import FabricAccount
internal import FabricNet

/// The logout journal's reachability of a homeserver, from the coordinator's connectivity as the runtime follows it
/// (ES 1.3.7): reachable when an answer arrived (`online`) or the path came back and nothing has failed since
/// (`unknown`); not while its connections fail (`serverUnreachable`) or the path is down (`pathUnsatisfied`).
package struct ConnectivityReachability: ServerReachabilitySource {
    /// The coordinator's connectivity.
    let connectivity: any ConnectivitySource

    /// The reachability `connectivity` reports.
    package init(connectivity: any ConnectivitySource) {
        self.connectivity = connectivity
    }

    /// Hands whether `homeserver` can be reached now, then each change of it, to `receive` until the calling task is
    /// cancelled.
    package func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Bool) -> Void) async {
        await connectivity.follow(homeserver) { state in
            switch state {
            case .online, .unknown: receive(true)
            case .serverUnreachable, .pathUnsatisfied: receive(false)
            }
        }
    }
}
