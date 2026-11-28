package import FabricAPI

/// Whether the server of an owed logout can be reached, as the request coordinator sees it (ES 1.3.7): reachable once a
/// request to it was answered, or once the network path came back and nothing has failed since; not while its
/// connections fail or the path is down. The logout journal ends a pause after a failed attempt at the first change to
/// reachable, so a sign-out confirmed while the server was out of reach reaches it as soon as it is back.
package protocol ServerReachabilitySource: Sendable {
    /// Hands whether `homeserver` can be reached now, then each change of it, to `receive` until the calling task is
    /// cancelled; a source that follows nothing returns at once.
    func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Bool) -> Void) async
}

/// No reachability is followed: every pause is waited out (the journal of tests whose servers never come back).
package struct UnfollowedReachability: ServerReachabilitySource {
    /// The source.
    package init() {}

    /// Reports nothing and returns at once.
    package func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Bool) -> Void) async {}
}
