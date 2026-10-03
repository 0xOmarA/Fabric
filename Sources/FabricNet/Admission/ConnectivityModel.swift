package import FabricAPI

/// Whether a homeserver can be reached (backbone 5.5 table, ES 1.3.7). Published only on change; the UI shows
/// "offline" only after 3 s in a non-`online` state, so one failed request never flashes a banner (N2).
package enum Connectivity: Sendable, Hashable {
    /// An answer arrived since the path was last restored.
    case online
    /// The network path is unsatisfied.
    case pathUnsatisfied
    /// Two consecutive connectivity failures with the path satisfied.
    case serverUnreachable
    /// Nothing proves either way yet (start, or the path just came back, STARTUP-10).
    case unknown
}

/// One connectivity change of one homeserver.
package struct ConnectivityChange: Sendable, Hashable {
    /// The homeserver.
    package let homeserver: HomeserverURL
    /// Its new state.
    package let connectivity: Connectivity

    /// A change of `homeserver` to `connectivity`.
    package init(homeserver: HomeserverURL, connectivity: Connectivity) {
        self.homeserver = homeserver
        self.connectivity = connectivity
    }
}

/// The per-homeserver connectivity machine of ES 1.3.7, driven only by connectivity failures, HTTP answers
/// and the path, never by storage, decoding or rejection failures, so a local fault never shows as offline.
struct ConnectivityModel: Sendable {
    /// The state and consecutive connectivity failures per homeserver.
    private var servers: [HomeserverURL: ServerReachability] = [:]
    /// Whether the path is satisfied now.
    private var path: PathCondition = .satisfied

    /// The state of `homeserver`.
    func connectivity(of homeserver: HomeserverURL) -> Connectivity {
        switch path {
        case .unsatisfied: .pathUnsatisfied
        case .satisfied: servers[homeserver]?.connectivity ?? .unknown
        }
    }

    /// Any HTTP answer from `homeserver` (2xx, 4xx and 5xx all prove reachability).
    mutating func answered(by homeserver: HomeserverURL) -> [ConnectivityChange] {
        update(homeserver) { _ in ServerReachability(connectivity: .online, consecutiveFailures: 0) }
    }

    /// A `.connectivity` failure of a request to `homeserver`.
    mutating func connectivityFailed(at homeserver: HomeserverURL) -> [ConnectivityChange] {
        guard path == .satisfied else {
            return []
        }
        return update(homeserver) { current in
            let failures = current.consecutiveFailures + 1
            switch current.connectivity {
            case .online, .unknown:
                return ServerReachability(connectivity: failures >= 2 ? .serverUnreachable : current.connectivity, consecutiveFailures: failures)
            case .serverUnreachable, .pathUnsatisfied:
                return ServerReachability(connectivity: current.connectivity, consecutiveFailures: failures)
            }
        }
    }

    /// The path changed: unsatisfied makes every server `pathUnsatisfied`; satisfied after unsatisfied makes
    /// them `unknown` until an answer arrives.
    mutating func pathChanged(to condition: PathCondition) -> [ConnectivityChange] {
        guard condition != path else {
            return []
        }
        let before = servers.keys.map { ($0, connectivity(of: $0)) }
        path = condition
        if condition == .satisfied {
            servers = servers.mapValues { _ in ServerReachability(connectivity: .unknown, consecutiveFailures: 0) }
        }
        return before.compactMap { homeserver, old in
            let new = connectivity(of: homeserver)
            return new == old ? nil : ConnectivityChange(homeserver: homeserver, connectivity: new)
        }
    }

    /// Applies `change` to one server and reports the published change, if any.
    private mutating func update(
        _ homeserver: HomeserverURL, _ change: (ServerReachability) -> ServerReachability
    ) -> [ConnectivityChange] {
        let old = connectivity(of: homeserver)
        servers[homeserver] = change(servers[homeserver] ?? ServerReachability(connectivity: .unknown, consecutiveFailures: 0))
        let new = connectivity(of: homeserver)
        return new == old ? [] : [ConnectivityChange(homeserver: homeserver, connectivity: new)]
    }
}

/// Whether the network path is satisfied, as the connectivity gate sees it.
enum PathCondition: Sendable, Equatable {
    /// Requests may go.
    case satisfied
    /// Requests wait or fail at once, per their `OfflineBehavior`.
    case unsatisfied
}

/// One homeserver's state with its failure streak.
private struct ServerReachability: Sendable {
    /// The published state while the path is satisfied.
    let connectivity: Connectivity
    /// Consecutive connectivity failures since the last answer.
    let consecutiveFailures: Int
}
