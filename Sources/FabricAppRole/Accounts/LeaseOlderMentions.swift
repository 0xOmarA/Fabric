package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricRuntime

/// Where the Mentions list asks the server for its older mentions (DESIGN.md 3.5.6, `GET /notifications`): the account's
/// `OlderMentionsLoader` while this process owns the account. A page commits through the fenced writer, so it is owner
/// work: a request made while another process owns answers `notOwned`, and the list says its older mentions could not
/// be loaded.
///
/// The loader of a lease is the runtime's (`AccountRuntime.olderMentionsLoader`), decrypting through the lease's own
/// decryption service, kept by the lease (`AccountRuntime.leaseScoped`) as `LeaseThreads` keeps its loader.
///
/// ```swift
/// let mentions = LeaseOlderMentions(account: key, coordinator: runtime.coordinator, sender: environment.network.sender, time: environment.time)
/// let model = MentionsListModel(own: device, rooms: .every, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, older: mentions)
/// ```
package actor LeaseOlderMentions: OlderMentionsRequesting {
    /// The account.
    private let account: AccountKey
    /// The ownership coordinator, for the lease.
    private let coordinator: OwnershipCoordinator
    /// The process's request sender.
    private let sender: any RequestSender
    /// The process's clocks: the loader's commits (backbone 3.7).
    private let time: TimeSource

    /// The server's mentions of `account` through the leases `coordinator` holds, committing on `time`'s continuous clock.
    package init(account: AccountKey, coordinator: OwnershipCoordinator, sender: any RequestSender, time: TimeSource) {
        self.account = account
        self.coordinator = coordinator
        self.sender = sender
        self.time = time
    }

    /// Fetches and stores one page of the server's mentions on the current lease's loader.
    package func olderMentions(from token: String?) async -> OlderMentionsResult {
        guard let runtime = await coordinator.runtime(of: account),
            case .current(let loader) = runtime.leaseScoped(OlderMentionsLoader.self, build: { runtime.olderMentionsLoader(sender: sender, time: time) })
        else {
            return .notOwned
        }
        do {
            return .stored(try await loader.page(from: token, trace: .random()))
        } catch {
            return .failed(error)
        }
    }
}
