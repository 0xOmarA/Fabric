package import FabricCore

/// Payload-free wakeups between Fabric processes (declared in FabricStore, implemented in FabricPlatform
/// over `DistributedNotificationCenter`, wired by FabricRuntime; backbone 2.5). Data never travels in a
/// signal; receivers read the stores, so a lost wakeup costs latency, never correctness.
///
/// A receiver waiting for the next signal is at a tracked wait (`TrackedStream`, backbone 3.7): idle for a manual
/// clock, and counted busy again by the delivery before it runs, whoever delivers it (the platform's observer queue,
/// a host's relay, a test). Implementations hand out their streams through `TrackedFanOut`.
package protocol ProcessSignals: Sendable {
    /// Posts a signal to every Fabric process of this user.
    func post(_ signal: ProcessSignal)
    /// Signals posted by other processes.
    func incoming() -> TrackedStream<ProcessSignal>
}

/// The closed set of wakeups (additions through backbone 10.5). Append-only once implemented: an older
/// process ignores a case it does not know.
package enum ProcessSignal: Sendable, Hashable {
    /// An account store committed (coalesced to one per 100 ms).
    case storeCommitted(AccountKey)
    /// A command was written to an account's inbox.
    case commandsSubmitted(AccountKey)
    /// The app asks the owner of an account to yield (3.3).
    case yieldRequested(AccountKey)
    /// An owner released an account's lock.
    case ownershipReleased(AccountKey)
    /// The registry changed (login, logout stage).
    case accountsChanged
    /// The agent's registration, authorisation or health changed (PN).
    case agentStatusChanged
    /// The headless role wrote an `activation_request` row in `agent.sqlite` (PN 1.8.7).
    case activationRequested
    /// The app asks the agent to perform one interactive sealing-key read while the user is present (EI 1.6).
    case sealingAccessRequested(AccountKey)
    /// The app asks the agent to write its log entries for an export (PN 1.14).
    case logExportRequested
    /// The app wrote agent access's registry module: a grant, a client, a step answer or a control request (agent
    /// access 4.3, 4.4; CR-W12-50, appended by W12.7d), so the agent re-reads its grants at once.
    case agentAccessChanged
    /// The agent wrote its log entries for the export the app requested (PN 1.14), so the app merges them at once.
    case logExportWritten
    /// The headless role passes on a request to quit Fabric that reached it rather than the app (a script's, the
    /// Dock's or Activity Monitor's `quit`; both roles share the bundle identifier): the app quits as from its Quit menu
    /// item. The end of the session is never passed on: each role hears that itself.
    case quitRequested
}
