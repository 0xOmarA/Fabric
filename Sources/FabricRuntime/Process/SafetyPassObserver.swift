/// Hears each run of the runtime's 5-minute safety pass (backbone 9.1; PN 1.4, 1.15), so a role can hang its own
/// periodic check on that wakeup instead of adding a timer of its own.
///
/// The agent checks the build on disk here (`restartOnUpdate`, PN 1.4, PN-S36): the vnode watch on the bundle's
/// `Info.plist` hears an update installed in place, but not a bundle moved aside or swapped by rename, nor a plist
/// missing for longer than the watch waits for it, and only this pass finds those.
///
/// ```swift
/// let environment = RuntimeEnvironment(..., safetyPasses: events)
/// // ProcessRuntime, every 5 minutes of awake time:
/// await environment.safetyPasses.safetyPassRan()
/// ```
package protocol SafetyPassObserver: Sendable {
    /// The safety pass just ran: every owned account imported and drained, every waiting account re-read.
    func safetyPassRan() async
}

/// Nobody listens: the app role, hosts and tests that do not count passes.
package struct NoSafetyPassObserver: SafetyPassObserver {
    /// The value.
    package init() {}

    /// Does nothing.
    package func safetyPassRan() async {}
}
