package import FabricAPI
package import FabricCore
package import FabricRuntime
package import FabricSearch

/// Where the search pane searches the server (DC 14.9, SEARCH-08): the account runtime's `AccountServerSearch` while
/// this process owns the account. A page is owner work (its results and context are stored as islands through the
/// fenced writer), so a page asked while another process owns fails with `ownershipLost`; the pane shows that failure
/// once and asking again retries, which after a handover reaches this process's own source.
///
/// The source of a lease is the runtime's (`AccountRuntime.serverSearch`), built at the lease's first page and kept by
/// the lease (`AccountRuntime.leaseScoped`), so it never holds the writer of a lease that ended (PN 1.15).
///
/// ```swift
/// let server = LeaseServerSearch(account: key, coordinator: runtime.coordinator, sender: environment.network.sender, time: environment.time)
/// let model = SearchModel(session: session, server: .available(ServerSearchSession(readers: readers, source: server, plaintext: DecryptedPayloadSearchSource())))
/// ```
package struct LeaseServerSearch: ServerSearchSource {
    /// The account.
    private let account: AccountKey
    /// The ownership coordinator, for the lease.
    private let coordinator: OwnershipCoordinator
    /// The process's request sender.
    private let sender: any RequestSender
    /// The process's clocks: the islands' commits (backbone 3.7).
    private let time: TimeSource

    /// Server search of `account` through the leases `coordinator` holds, committing on `time`'s continuous clock.
    package init(account: AccountKey, coordinator: OwnershipCoordinator, sender: any RequestSender, time: TimeSource) {
        self.account = account
        self.coordinator = coordinator
        self.sender = sender
        self.time = time
    }

    /// One page through the current lease's source.
    package func search(_ request: ServerSearchRequest) async throws(ServerSearchFailure) -> ServerSearchPage {
        guard let runtime = await coordinator.runtime(of: account),
            case .current(let source) = runtime.leaseScoped(AccountServerSearch.self, build: { runtime.serverSearch(sender: sender, time: time) })
        else {
            throw .failed(.ownershipLost)
        }
        return try await source.search(request)
    }

    /// Asks the current lease's reading of public rooms not joined for a pass and waits for its first round, at most
    /// `PublicReadingBoard.searchWait` (OWNER-5); nil when no reading runs in this process (no lease here, the agent, or the
    /// history sync off).
    package func publicRooms() async -> PublicReadingWait? {
        guard let runtime = await coordinator.runtime(of: account), let round = runtime.publicReading.ask() else {
            return nil
        }
        return await runtime.publicReading.waitForRound(round, within: PublicReadingBoard.searchWait, time: time)
    }
}
