internal import FabricCore
package import FabricStore
internal import os

/// The agent's applier of Clear History… and Forget All Apps… (agent access 11, CR-W12-108): it reads the registry's
/// `clear_activity_before` and `forget_all` rows and applies each to `agent.sqlite` once, only when it is genuine and
/// current. The agent's composition runs it at start and on every `agentAccessChanged` (W12.7e wires it).
///
/// A request is applied only when all of these hold, else it changes nothing:
/// - its module generation equals the module's current one (an approval written after it makes it stale, so a saved
///   `forget_all` written back later erases nothing);
/// - every MAC it carries for a registered account verifies under that account's control key (a bad one is a `fault`);
///   a `forget_all`, which erases every account's rows, needs the MAC of every registered account, and needs none
///   while no account is registered, since nothing sealed is left to protect;
/// - it names this `agent.sqlite`'s file id (a request made against a file that was since recreated names one that no
///   longer exists);
/// - its id is not yet in `access_control_applied`, which the store writes in the transaction that applies it.
///
/// ```swift
/// let applier = AccessControlApplier(registry: registry, store: store, accounts: { registeredKeyrings() }, signals: signals)
/// _ = await applier.applyPending()
/// ```
package struct AccessControlApplier: Sendable {
    /// The registry module.
    private let registry: AgentAccessRegistry
    /// `agent.sqlite`.
    private let store: AgentStatusStore
    /// The registered accounts' keys.
    private let accounts: @Sendable () async -> [AccessKeyring]
    /// Where `agentStatusChanged` is posted after a request changed the log, so the app's pane re-reads it.
    private let signals: any ProcessSignals

    /// An applier from the registry to `store`, checking MACs under `accounts`' control keys.
    package init(
        registry: AgentAccessRegistry, store: AgentStatusStore, accounts: @escaping @Sendable () async -> [AccessKeyring], signals: any ProcessSignals
    ) {
        self.registry = registry
        self.store = store
        self.accounts = accounts
        self.signals = signals
    }

    /// Applies every pending clear and forget request that is genuine and current; answers what each did, oldest first.
    package func applyPending() async -> [ControlDecision] {
        let requests: [ControlRequest]
        let generation: Int64
        do {
            requests = try await registry.controlRequests()
            generation = try await registry.generation()
        } catch {
            Log.agentAccess.error("the agent-access control requests could not be read: \(String(describing: error), privacy: .public)")
            return []
        }
        let keys = await accounts()
        var decisions: [ControlDecision] = []
        for request in requests {
            decisions.append(await decide(request, generation: generation, keys: keys))
        }
        if decisions.contains(where: { $0.verdict == .applied }) {
            signals.post(.agentStatusChanged)
        }
        return decisions
    }

    /// What to do with one request.
    private func decide(_ request: ControlRequest, generation: Int64, keys: [AccessKeyring]) async -> ControlDecision {
        guard request.generation == generation else {
            return ControlDecision(id: request.id, verdict: .stale)
        }
        let covered: [AccessKeyring]
        switch request.action {
        case .stepAnswer:
            return ControlDecision(id: request.id, verdict: .notAControl)
        case .clearActivity:
            covered = keys.filter { request.macs[$0.account] != nil }
        case .forgetAll:
            covered = keys
        }
        guard request.verifies(for: covered) else {
            Log.agentAccess.fault("an agent-access control request's MAC did not verify; it is ignored")
            return ControlDecision(id: request.id, verdict: .macRefused)
        }
        let outcome: ControlApplyOutcome
        do {
            outcome = try await store.applyControl(request, covered: Set(covered.map(\.account)), accountless: Self.clearsAccountless(request, keys: keys))
        } catch {
            Log.agentAccess.error("an agent-access control request could not be applied: \(String(describing: error), privacy: .public)")
            return ControlDecision(id: request.id, verdict: .notWritten)
        }
        switch outcome {
        case .applied: return ControlDecision(id: request.id, verdict: .applied)
        case .alreadyApplied: return ControlDecision(id: request.id, verdict: .alreadyApplied)
        case .otherFile: return ControlDecision(id: request.id, verdict: .otherFile)
        case .notAControl: return ControlDecision(id: request.id, verdict: .notAControl)
        }
    }

    /// Whether the account-less rows go with `request` (11): with a request that verified for at least one account, or
    /// with a forget made while no account is registered.
    private static func clearsAccountless(_ request: ControlRequest, keys: [AccessKeyring]) -> Bool {
        switch request.action {
        case .stepAnswer: false
        case .clearActivity: keys.contains { request.macs[$0.account] != nil }
        case .forgetAll: true
        }
    }
}

/// What the applier did with one request (agent access 11).
package struct ControlDecision: Sendable, Hashable {
    /// The request.
    package let id: ControlRequestID
    /// What happened.
    package let verdict: ControlVerdict
}

/// Why a request was or was not applied (agent access 11).
package enum ControlVerdict: Sendable, Hashable {
    /// Applied now.
    case applied
    /// Applied before; nothing changed.
    case alreadyApplied
    /// It names an older module generation; nothing changed.
    case stale
    /// A MAC it needs is missing or does not verify; nothing changed (a `fault`).
    case macRefused
    /// It names another `agent.sqlite` file; nothing changed.
    case otherFile
    /// A step answer, which the step runner reads.
    case notAControl
    /// `agent.sqlite` could not be written; the next pass tries again.
    case notWritten
}
