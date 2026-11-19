package import FabricCore
package import FabricRuntime
package import FabricStore
internal import FabricWork
internal import os

/// The `fab1.a.attention` notices of agent access (agent access 2.7, 4.7): when an agent-origin operation enters
/// `needsUser` after its call returned (the usual case: a comparison waits for the other device first), the agent
/// learns it from the account's change wakeups and posts "Claude Code's request needs you in Fabric" once per operation
/// and reason, whatever background delivery says. It follows the granted accounts, as `AccessDemand` does; an
/// operation that leaves `needsUser` and enters it again for another reason posts again, the same reason never twice in
/// one agent start: each noticed operation and reason is kept while the operation lives (it is not final), also while
/// it runs or waits for another reason, and dropped once the operation is final, which it never leaves.
///
/// ```swift
/// let attention = AttentionNotices(time: time, operations: source, names: GrantClientNames(grants: grants), notices: notices)
/// await attention.follow(grantedAccounts)
/// ```
package actor AttentionNotices {
    /// The clock whose activity tracks the watches.
    private let time: TimeSource
    /// The operations waiting for the user, and each account's wakeups.
    private let operations: any NeedsUserOperationsSource
    /// The clients' measured names.
    private let names: any ClientNames
    /// Where the notices go.
    private let notices: any AgentAccessNotices
    /// The watch of each followed account.
    private var watches: [AccountKey: Task<Void, Never>] = [:]
    /// The operations and reasons already noticed, by account; kept while their operation lives, also when the account
    /// stops being followed, so a grant given again within the agent start does not notice them twice.
    private var noticed: [AccountKey: Set<WaitingForUser>] = [:]

    /// Notices of the operations `operations` reads, naming clients by `names`, posted to `notices`.
    package init(time: TimeSource, operations: any NeedsUserOperationsSource, names: any ClientNames, notices: any AgentAccessNotices) {
        self.time = time
        self.operations = operations
        self.names = names
        self.notices = notices
    }

    /// Follows exactly `accounts` (the granted accounts): a watch starts for each new one and stops for each that left.
    package func follow(_ accounts: Set<AccountKey>) {
        for (account, watch) in watches where !accounts.contains(account) {
            watch.cancel()
            watches[account] = nil
        }
        for account in accounts where watches[account] == nil {
            let changes = operations.changes(of: account)
            watches[account] = time.activity.root("access.attention.watch") { [weak self] in
                for await _ in changes {
                    guard !Task.isCancelled else {
                        return
                    }
                    await self?.read(account)
                }
            }
        }
    }

    /// Stops every watch.
    package func stop() {
        for watch in watches.values {
            watch.cancel()
        }
        watches = [:]
    }

    /// Posts the notice of every operation of `account` that waits for the user for a reason not noticed yet, and
    /// forgets the noticed pairs of operations that are final now. Each pair is claimed before its notice is prepared,
    /// so a read of a watch started meanwhile never posts it too; a read whose watch stopped meanwhile posts nothing
    /// once the grant is withdrawn, and gives its claim back, so the account granted later notices the pair.
    private func read(_ account: AccountKey) async {
        let reading: NeedsUserReading
        do {
            reading = try await operations.needingUser(of: account)
        } catch {
            Log.agentAccess.error("the operations waiting for the user could not be read; no attention notice this time")
            return
        }
        guard !Task.isCancelled else {
            return
        }
        noticed[account] = noticed[account, default: []].filter { reading.live.contains($0.command) }
        for operation in reading.waiting where !noticed[account, default: []].contains(operation) {
            noticed[account, default: []].insert(operation)
            let name = await names.name(of: operation.client)
            // Withdrawn meanwhile: nothing is posted. Granted again meanwhile: the new watch's read found the pair
            // claimed, so this read posts it.
            guard !Task.isCancelled || watches[account] != nil else {
                noticed[account]?.remove(operation)
                return
            }
            guard let name else {
                continue
            }
            await notices.post(.attention(AccessAttentionNotice(account: account, command: operation.command, reason: operation.reason, client: name)))
        }
    }
}

/// One agent-origin operation waiting for the user, for one reason (agent access 4.7).
package struct WaitingForUser: Sendable, Hashable {
    /// The operation's command.
    package let command: CommandID
    /// The client whose call made it.
    package let client: ClientKey
    /// The needs-user reason's code (`WaitReasonName`).
    package let reason: String

    /// An operation from its parts.
    package init(command: CommandID, client: ClientKey, reason: String) {
        self.command = command
        self.client = client
        self.reason = reason
    }
}

/// What one read of an account's agent operations says to `AttentionNotices` (agent access 4.7): which operations live
/// (are not final) and which of them wait for the user, and why.
package struct NeedsUserReading: Sendable, Equatable {
    /// The commands of every live agent-origin operation, the waiting ones included.
    package let live: Set<CommandID>
    /// The live operations in `needsUser`, each with its reason.
    package let waiting: [WaitingForUser]

    /// A reading of `waiting` among `live`; a waiting operation is live whether or not `live` names it.
    package init(live: Set<CommandID>, waiting: [WaitingForUser]) {
        self.live = live.union(waiting.map(\.command))
        self.waiting = waiting
    }
}

/// Where `AttentionNotices` reads (agent access 4.7): `ProcessOperationsSource` over each account's store.
package protocol NeedsUserOperationsSource: Sendable {
    /// The live agent-origin operations of `account`, and the ones in `needsUser` with their reasons.
    func needingUser(of account: AccountKey) async throws(StoreFailure) -> NeedsUserReading
    /// A wakeup now and at every commit of `account`'s store or inbox.
    func changes(of account: AccountKey) -> TrackedStream<Void>
}

/// The measured names of approved clients, as the notices name them (agent access 4.5, 4.7).
package protocol ClientNames: Sendable {
    /// The name of `client`, escaped and capped; absent when no verified record names it now (a revoked client).
    func name(of client: ClientKey) async -> String?
}

/// The names in the verified grant set.
package struct GrantClientNames: ClientNames {
    /// The verified grants.
    private let grants: AgentAccessGrants

    /// Names from `grants`.
    package init(grants: AgentAccessGrants) {
        self.grants = grants
    }

    /// The measured display name of `client`'s verified record.
    package func name(of client: ClientKey) async -> String? {
        guard case .verified(let set) = await grants.current(), let record = set.clients[client] else {
            return nil
        }
        return SheetText.name(record.identity.displayName)
    }
}

extension ProcessOperationsSource: NeedsUserOperationsSource {
    /// The live agent-origin operations of `account`, and the ones in `needsUser`.
    package func needingUser(of account: AccountKey) async throws(StoreFailure) -> NeedsUserReading {
        let live = try await liveOperations(of: account)
        let waiting = live.compactMap { operation -> WaitingForUser? in
            guard case .needsUser(let reason) = operation.status else {
                return nil
            }
            return WaitingForUser(command: operation.command, client: operation.origin.client, reason: reason.wait.rawValue)
        }
        return NeedsUserReading(live: Set(live.map(\.command)), waiting: waiting)
    }
}
