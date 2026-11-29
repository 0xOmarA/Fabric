package import FabricCore
internal import FabricAccount
internal import FabricStore
internal import FabricWork
internal import os

/// Each account's readers and inbox as any part of one process reaches them (backbone 3.4: any process reads the
/// stores and submits commands): the owner's while this process owns the account, otherwise a reader pool and an
/// inbox writer opened on demand and kept for the process. The notification response router, the destination
/// resolver and the UI's command producers go through it.
///
/// A store is read and an inbox row sealed with the account's key, which this process holds only after a custody
/// check found the Keychain item matched to the store (EI 1.7). The ownership loop runs that check before it acquires,
/// but the agent's loop waits for the app to quit before its check, so an agent that receives a notification response
/// while the app owns the account never ran one. Before a store is opened for a non-owner, a process whose key is not
/// available runs the check itself (it reads, publishes the key on a match, and writes nothing); without it the
/// response's command could not be sealed and would never reach the owner (PN-S57).
///
/// ```swift
/// let accounts = ProcessAccounts(environment: environment, coordinator: coordinator)
/// let router = NotificationResponseRouter(routing: routing, resolver: StoreDestinationResolver(readers: accounts), submitters: accounts)
/// ```
package actor ProcessAccounts: ResponseSubmitters, AccountReaders {
    /// The process's environment.
    private let environment: RuntimeEnvironment
    /// The ownership coordinator, for the owner's components.
    private let coordinator: OwnershipCoordinator
    /// Reader pools opened by this process.
    private var pools: [AccountKey: ReaderPool] = [:]
    /// The accounts whose last pool open in this process met `busy` past its wait: another process holds the store
    /// (N28L-26), which passes by itself, unlike a store that cannot be read.
    private var busyOpens: Set<AccountKey> = []
    /// Inbox submitters opened by this process.
    private var inboxes: [AccountKey: InboxCommandSubmitter] = [:]

    /// Access for one process.
    package init(environment: RuntimeEnvironment, coordinator: OwnershipCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
    }

    /// `account`'s submitter: the owner's, or an inbox writer of this process.
    package func submitter(for account: AccountKey) async -> SubmitterLookup {
        if let runtime = await coordinator.runtime(of: account) {
            return .submitter(runtime.submitter)
        }
        await ensureSealingKey(of: account)
        if let open = inboxes[account] {
            return .submitter(open)
        }
        let store = StoreLocation(root: environment.paths, account: account)
        let role = environment.role.processRole
        do {
            let modules = try SchemaModuleSet.inbox
            let inbox = try await InboxWriter.open(
                store.paths, profile: environment.role.connectionProfile, sealing: environment.custodian.sealingKey(for: account), modules: modules)
            let submitter = InboxCommandSubmitter(
                inbox: inbox, account: account, role: role, signals: environment.signals, localImports: ImportTrigger(),
                stamping: environment.commandStamping)
            inboxes[account] = submitter
            return .submitter(submitter)
        } catch {
            Log.intents.error("the inbox of an account could not be opened: \(cases: error)")
            return .unavailable
        }
    }

    /// Whether the last open of `account`'s readers in this process failed only because another process held the store
    /// past the readers' busy wait (`busy`), so a later open can succeed by itself.
    package func lastOpenWasBusy(_ account: AccountKey) -> Bool {
        busyOpens.contains(account)
    }

    /// `account`'s readers: the owner's, or a pool of this process.
    package func readers(for account: AccountKey) async -> ReaderLookup {
        if let runtime = await coordinator.runtime(of: account) {
            return .readers(runtime.readers)
        }
        await ensureSealingKey(of: account)
        if let open = pools[account] {
            return .readers(open)
        }
        let store = StoreLocation(root: environment.paths, account: account)
        let role = environment.role
        do {
            let pool = try ReaderPool(
                store: store, connections: role.readerCount, profile: role.connectionProfile, sealing: environment.custodian.sealingKey(for: account),
                census: environment.resources)
            pools[account] = pool
            busyOpens.remove(account)
            return .readers(pool)
        } catch {
            if case .busy = error {
                busyOpens.insert(account)
            } else {
                busyOpens.remove(account)
            }
            return .unavailable
        }
    }

    /// Runs the custody check for `account` when this process does not hold its sealing key, so the check publishes
    /// it (EI 1.7). The verdict itself is the ownership loop's to act on: health, retirement and acquisition stay
    /// there, and a store the check refuses simply keeps the key unavailable, so the open that follows fails with
    /// `sealingKeyUnavailable` as before. Agent access calls it for every registered account before it MACs a request
    /// or a control or verifies the grants (agent access 4.3), since in a process that owns no account (the agent while
    /// the app runs) nothing else would read the key.
    package func ensureSealingKey(of account: AccountKey) async {
        guard case .unavailable = environment.custodian.sealingKey(for: account).currentSealingKey() else {
            return
        }
        let deadline: KeychainDeadline =
            switch environment.role.behaviour {
            case .app: .launch
            case .agent: .background
            }
        let check = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        _ = await check.check(account, deadline: deadline)
        switch environment.custodian.sealingKey(for: account).currentSealingKey() {
        case .available: Log.intents.info("a custody check outside the ownership loop made an account's sealing key available")
        case .unavailable: Log.intents.notice("a custody check outside the ownership loop left an account's sealing key unavailable")
        }
    }

    /// Forgets what was opened for `account` (it was logged out or removed).
    package func forget(_ account: AccountKey) {
        pools[account] = nil
        busyOpens.remove(account)
        inboxes[account] = nil
    }
}
