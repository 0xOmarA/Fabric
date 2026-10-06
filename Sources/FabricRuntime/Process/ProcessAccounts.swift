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
        if let open = inboxes[account] {
            return .submitter(open)
        }
        let store = StoreLocation(root: environment.paths, account: account)
        let role = environment.role.processRole
        do {
            let modules = try SchemaModuleSet.inbox
            let inbox = try await InboxWriter.open(
                store.paths, profile: ConnectionProfile(role), sealing: environment.custodian.sealingKey(for: account), modules: modules)
            let submitter = InboxCommandSubmitter(inbox: inbox, account: account, role: role, signals: environment.signals, localImports: ImportTrigger())
            inboxes[account] = submitter
            return .submitter(submitter)
        } catch {
            Log.intents.error("the inbox of an account could not be opened: \(String(describing: error), privacy: .public)")
            return .unavailable
        }
    }

    /// `account`'s readers: the owner's, or a pool of this process.
    package func readers(for account: AccountKey) async -> ReaderLookup {
        if let runtime = await coordinator.runtime(of: account) {
            return .readers(runtime.readers)
        }
        if let open = pools[account] {
            return .readers(open)
        }
        let store = StoreLocation(root: environment.paths, account: account)
        let role = environment.role.processRole
        do {
            let pool = try ReaderPool(
                store: store, connections: ReaderCount.forRole(role), profile: ConnectionProfile(role), sealing: environment.custodian.sealingKey(for: account))
            pools[account] = pool
            return .readers(pool)
        } catch {
            return .unavailable
        }
    }

    /// Forgets what was opened for `account` (it was logged out or removed).
    package func forget(_ account: AccountKey) {
        pools[account] = nil
        inboxes[account] = nil
    }
}
