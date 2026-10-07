package import FabricCore
package import FabricRuntime

/// Each account's readers and inbox for the agent's notification response router (PN 1.8.7), across running episodes:
/// the router is installed once per process, while each episode has its own `ProcessRuntime` and so its own
/// `ProcessAccounts`. This forwards to the newest episode's; before the first episode, and while dormant, the accounts
/// of a runtime that is built but never run open inboxes and readers on demand, so a response received by a dormant
/// agent is still committed to the account's inbox (the inbox never refuses a writer, backbone 3.8).
///
/// ```swift
/// let accounts = EpisodeAccounts(initial: spare.accounts)
/// let router = NotificationResponseRouter(routing: .headless(relay), resolver: StoreDestinationResolver(readers: accounts), submitters: accounts)
/// await accounts.switchTo(runtime.accounts)      // a new episode starts
/// ```
package actor EpisodeAccounts: ResponseSubmitters, AccountReaders {
    /// The accounts responses go through now.
    private var current: ProcessAccounts

    /// Accounts starting with `initial`.
    package init(initial: ProcessAccounts) {
        current = initial
    }

    /// Makes `accounts` (a new episode's) the ones responses go through.
    package func switchTo(_ accounts: ProcessAccounts) {
        current = accounts
    }

    /// `account`'s submitter through the current accounts.
    package func submitter(for account: AccountKey) async -> SubmitterLookup {
        await current.submitter(for: account)
    }

    /// `account`'s readers through the current accounts.
    package func readers(for account: AccountKey) async -> ReaderLookup {
        await current.readers(for: account)
    }
}
