package import FabricCore
internal import FabricWork
internal import os

/// An approval event the agent observes (agent access 11): what changed for one client between two verified readings
/// of the grants.
package enum ApprovalEvent: String, Sendable, Hashable, CaseIterable {
    /// The client was approved.
    case approved
    /// A grant's scope or consented classes grew.
    case widened
    /// A grant's scope or consented classes shrank.
    case narrowed
    /// The accounts the client is approved on changed.
    case accountsChanged = "accounts_changed"
    /// The client's approval was removed.
    case revoked
    /// The client was denied.
    case denied
}

/// One observed event: the client, the event and the accounts it concerns.
package struct ObservedApproval: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// What happened.
    package let event: ApprovalEvent
    /// The accounts it concerns (empty for a denial).
    package let accounts: Set<AccountKey>
    /// The client's access after it, while it holds a grant: the widest scope of its grants.
    package let scope: AccessScope?

    /// An event of its parts.
    init(client: ClientKey, event: ApprovalEvent, accounts: Set<AccountKey>, scope: AccessScope? = nil) {
        self.client = client
        self.event = event
        self.accounts = accounts
        self.scope = scope
    }
}

/// Records approval events in the activity log (agent access 11): the agent's composition hands it every reading of
/// the grants it makes after `agentAccessChanged` (W12.7e wires it), and it writes one row per event it sees between
/// the last verified reading and this one. The agent never writes a grant, so it learns of approvals only this way.
///
/// The first verified reading after a start is the baseline and records nothing (what changed while the agent was not
/// running is not observed). A reading that is not verified (access off, the anchor not authenticating) changes no
/// baseline and records nothing: it says nothing about what the user decided. An event of one account carries that
/// account; an event of several accounts, or a denial, is account-less (11). Every event is dated: on its account's
/// homeserver clock, or for an account-less one on a registered account's clock already known (Law 14: never a local
/// instant). An event of an approved client names its access after it.
///
/// ```swift
/// let events = await approvals.observe(await grants.current())
/// ```
package actor ApprovalEventRecorder {
    /// `agent.sqlite`.
    private let store: AgentStatusStore
    /// Each account's homeserver time now, `nil` while unknown.
    private let serverTime: @Sendable (AccountKey) async -> ServerInstant?
    /// A registered account's homeserver time now, `nil` while none is known.
    private let anyTime: @Sendable () async -> ServerInstant?
    /// The app's refresh signal.
    private let signal: ActivitySignal
    /// The last verified reading's approvals; `nil` before the first.
    private var baseline: [ClientKey: ClientApprovalState]?

    /// A recorder into `store`, dating rows with `serverTime`, or `anyTime` for an event of no account whose clock is
    /// known.
    package init(
        store: AgentStatusStore, serverTime: @escaping @Sendable (AccountKey) async -> ServerInstant?,
        anyTime: @escaping @Sendable () async -> ServerInstant? = { nil }, signal: ActivitySignal
    ) {
        self.store = store
        self.serverTime = serverTime
        self.anyTime = anyTime
        self.signal = signal
    }

    /// Observes `reading`, records the events since the last verified one and answers them.
    @discardableResult
    package func observe(_ reading: GrantSetReading) async -> [ObservedApproval] {
        guard case .verified(let set) = reading else {
            return []
        }
        let current = Self.states(of: set)
        defer {
            baseline = current
        }
        guard let baseline else {
            return []
        }
        let events = Self.events(from: baseline, to: current)
        var written = false
        for event in events {
            let account = event.accounts.count == 1 ? event.accounts.first : nil
            let at = await time(of: event)
            do {
                _ = try await store.appendActivity(
                    ActivityRecord(
                        client: event.client, account: account, tool: nil, outcome: .approval(event: event.event.rawValue, scope: event.scope), operation: nil,
                        at: at))
                written = true
            } catch {
                Log.agentAccess.error("an agent-access approval event could not be written: \(String(describing: error), privacy: .public)")
            }
        }
        if written {
            await signal.changed()
        }
        return events
    }

    /// The time of `event`: its account's homeserver clock when it concerns exactly one, else a registered account's
    /// clock already known (`anyTime`). An event of several accounts never asks each of their servers in turn: a
    /// request for one whose clock is unknown would be the one in flight when that account's own call needs its clock,
    /// and that call would wait on it.
    private func time(of event: ObservedApproval) async -> ServerInstant? {
        if event.accounts.count == 1, let account = event.accounts.first, let now = await serverTime(account) {
            return now
        }
        return await anyTime()
    }

    /// The approvals of a verified set.
    private static func states(of set: VerifiedGrantSet) -> [ClientKey: ClientApprovalState] {
        var states: [ClientKey: ClientApprovalState] = [:]
        for (key, record) in set.clients {
            switch record.decision {
            case .denied:
                states[key] = .denied
            case .approved:
                var grants: [AccountKey: GrantShape] = [:]
                for grant in set.grants[key] ?? [] {
                    grants[grant.account] = GrantShape(scope: grant.body.scope, classes: grant.body.consentedClasses)
                }
                states[key] = .approved(grants)
            }
        }
        return states
    }

    /// The events between two readings, in client order.
    static func events(from old: [ClientKey: ClientApprovalState], to new: [ClientKey: ClientApprovalState]) -> [ObservedApproval] {
        var events: [ObservedApproval] = []
        for client in Set(old.keys).union(new.keys).sorted(by: { $0.hex < $1.hex }) {
            switch (old[client], new[client]) {
            case (.approved(let before), .approved(let after)):
                events += changes(of: client, from: before, to: after)
            case (.approved(let before), .denied):
                events.append(ObservedApproval(client: client, event: .denied, accounts: Set(before.keys)))
            case (.approved(let before), .none):
                events.append(ObservedApproval(client: client, event: .revoked, accounts: Set(before.keys)))
            case (.denied, .approved(let after)), (.none, .approved(let after)):
                events.append(ObservedApproval(client: client, event: .approved, accounts: Set(after.keys), scope: scope(of: after)))
            case (.none, .denied):
                events.append(ObservedApproval(client: client, event: .denied, accounts: []))
            case (.denied, .none):
                events.append(ObservedApproval(client: client, event: .revoked, accounts: []))
            case (.denied, .denied), (.none, .none):
                break
            }
        }
        return events
    }

    /// The events of a client approved in both readings: its accounts, then each kept account's scope and classes.
    private static func changes(of client: ClientKey, from before: [AccountKey: GrantShape], to after: [AccountKey: GrantShape]) -> [ObservedApproval] {
        var events: [ObservedApproval] = []
        let level = scope(of: after)
        if Set(before.keys) != Set(after.keys) {
            events.append(
                ObservedApproval(client: client, event: .accountsChanged, accounts: Set(before.keys).symmetricDifference(after.keys), scope: level))
        }
        var widened: Set<AccountKey> = []
        var narrowed: Set<AccountKey> = []
        for (account, old) in before {
            guard let new = after[account], new != old else {
                continue
            }
            if new.scope > old.scope || !new.classes.isSubset(of: old.classes) {
                widened.insert(account)
            }
            if new.scope < old.scope || !old.classes.isSubset(of: new.classes) {
                narrowed.insert(account)
            }
        }
        if !widened.isEmpty {
            events.append(ObservedApproval(client: client, event: .widened, accounts: widened, scope: level))
        }
        if !narrowed.isEmpty {
            events.append(ObservedApproval(client: client, event: .narrowed, accounts: narrowed, scope: level))
        }
        return events
    }

    /// The widest scope of `grants`, `nil` for none.
    private static func scope(of grants: [AccountKey: GrantShape]) -> AccessScope? {
        grants.values.map(\.scope).max()
    }
}

/// One client's approval as a verified reading shows it.
enum ClientApprovalState: Sendable, Hashable {
    /// Approved with these grants.
    case approved([AccountKey: GrantShape])
    /// Denied.
    case denied
}

/// What an approval event compares of one grant.
struct GrantShape: Sendable, Hashable {
    /// The scope.
    let scope: AccessScope
    /// The consented classes.
    let classes: Set<ActionClass>
}
