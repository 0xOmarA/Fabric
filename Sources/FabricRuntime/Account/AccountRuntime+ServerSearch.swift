package import FabricAPI
package import FabricCore
internal import FabricSync

extension AccountRuntime {
    /// The server search source of this lease (DC 14.9): the lease's writer stores each page's results and context as
    /// islands, with DC's settlement decrypting through the lease's own decryption service, as the lease's
    /// `/context` islands are (`paginationController`). The app's search pane keeps it with `leaseScoped`, so it
    /// never holds the writer of a lease that ended.
    ///
    /// ```swift
    /// let source = runtime.leaseScoped(AccountServerSearch.self) { runtime.serverSearch(sender: sender, time: time) }
    /// ```
    package nonisolated func serverSearch(sender: any RequestSender, time: TimeSource) -> AccountServerSearch {
        let settlement = FetchedEventSettlement(account: context.user, payloads: DecryptionPayloads(decryption: owner.assembly.services.decryption))
        return AccountServerSearch(sender: sender, account: account, islands: ServerSearchIslands(writer: writer, settlement: settlement, time: time))
    }
}
