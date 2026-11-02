package import FabricAPI
package import FabricCore

/// Each account's readers, inbox and request sender as one serving process reaches them across its episodes (agent
/// access 2.6, CR-W12-53; PN 1.8.7). The agent role and the agent host build one per process and switch it to each new
/// episode's runtime, because the notification response router and agent access are installed once per process while
/// every episode has its own `ProcessRuntime` and so its own `ProcessAccounts` and network.
///
/// It forwards to the newest episode. Before the first episode, and while no episode runs, readers and inboxes come
/// from the accounts of a runtime that is built but never run, which open them on demand, so a response or a command
/// received by an idle process still reaches the account's inbox (the inbox never refuses a writer, backbone 3.8). A
/// request sender has no such stand-in: a never-run runtime's coordinator has no lease's tokens to refresh, so
/// `requestSender(for:)` waits until an episode is switched in (in `serving(.onDemand)` the episode a call's demand
/// starts, agent access 2.4), and the caller bounds the wait by its own deadline.
///
/// ```swift
/// let access = ProcessAccess(initial: spare.accounts)
/// let router = NotificationResponseRouter(routing: .headless(relay), resolver: StoreDestinationResolver(readers: access), submitters: access)
/// await access.switchTo(ProcessAccess.Episode(accounts: runtime.accounts, sender: runtime.environment.network.sender))
/// let sender = await access.requestSender(for: key)        // waits for an episode when none runs
/// ```
package actor ProcessAccess: ResponseSubmitters, AccountReaders {
    /// What one running episode lends the process.
    package struct Episode: Sendable {
        /// The episode's accounts: the owner's readers and inbox when it owns, pools and inbox writers otherwise.
        package let accounts: ProcessAccounts
        /// The episode's request sender.
        package let sender: any RequestSender

        /// An episode lending `accounts` and `sender`.
        package init(accounts: ProcessAccounts, sender: any RequestSender) {
            self.accounts = accounts
            self.sender = sender
        }
    }

    /// Where readers and inboxes come from now.
    private enum Source {
        /// No episode runs: the never-run runtime's accounts.
        case idle(ProcessAccounts)
        /// An episode runs.
        case running(Episode)
    }

    /// The idle stand-in kept for when an episode ends.
    private let idleAccounts: ProcessAccounts
    /// The current source.
    private var source: Source
    /// Woken at every switch, for senders waited on.
    private let switched = WakeSignal()

    /// Access starting idle over `initial`, a never-run runtime's accounts.
    package init(initial: ProcessAccounts) {
        idleAccounts = initial
        source = .idle(initial)
    }

    /// Makes `episode` (a new episode's) the one readers, inboxes and senders come from.
    package func switchTo(_ episode: Episode) {
        source = .running(episode)
        switched.notify()
    }

    /// The episode ended: readers and inboxes come from the idle stand-in again and senders wait for the next episode.
    package func episodeEnded() {
        source = .idle(idleAccounts)
        switched.notify()
    }

    /// `account`'s submitter through the current source.
    package func submitter(for account: AccountKey) async -> SubmitterLookup {
        await accounts.submitter(for: account)
    }

    /// `account`'s readers through the current source.
    package func readers(for account: AccountKey) async -> ReaderLookup {
        await accounts.readers(for: account)
    }

    /// The running episode's request sender for `account`, waiting until an episode runs, or `.cancelled` when the
    /// calling task is cancelled first (a call's deadline, which answers the retryable `waiting_for_owner`, agent
    /// access 6.2).
    package func requestSender(for account: AccountKey) async -> SenderLookup {
        while !Task.isCancelled {
            let generation = switched.generation
            if case .running(let episode) = source {
                return .sender(episode.sender)
            }
            await switched.wait(since: generation)
        }
        return .cancelled
    }

    /// Whether an episode runs now (the host's `servingPlan` probe and tests).
    package var episodeRunning: Bool {
        switch source {
        case .idle: false
        case .running: true
        }
    }

    /// The accounts of the current source.
    private var accounts: ProcessAccounts {
        switch source {
        case .idle(let accounts): accounts
        case .running(let episode): episode.accounts
        }
    }
}

/// A request sender as `ProcessAccess.requestSender(for:)` found it.
package enum SenderLookup: Sendable {
    /// The running episode's sender.
    case sender(any RequestSender)
    /// The wait was cancelled before an episode ran.
    case cancelled
}
