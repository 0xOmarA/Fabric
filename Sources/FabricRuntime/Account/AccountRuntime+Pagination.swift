package import FabricAPI
package import FabricCore
package import FabricSync

extension AccountRuntime {
    /// A `PaginationController` over this lease (DC 7.4, ES 1.8.5): the lease's writer, readers and intent kinds, with
    /// DC's settlement decrypting every page, `/context` island and thread gap page through the lease's own decryption
    /// service (EI 1.20, 1.22); thread views fill their gaps through it (DC 8.5). That service reads the owner's sources (stored events, membership at the event, the notification ledger's
    /// relevance and the key backup's state), so an event a timeline pages gets the reason, key request and priority it
    /// would get from sync or the notification gap fill; a service over detached sources classified such events
    /// `unknown`, requested no key and overwrote a reason sync had recorded. The app's lease pagination and the host's
    /// `paginate` line build their controller here and keep it with `leaseScoped`, so the two wirings cannot drift.
    ///
    /// ```swift
    /// let controller = runtime.leaseScoped(PaginationController.self) { runtime.paginationController(sender: sender, time: time) }
    /// ```
    package nonisolated func paginationController(sender: any RequestSender, time: TimeSource) -> PaginationController {
        let settlement = FetchedEventSettlement(account: context.user, payloads: DecryptionPayloads(decryption: owner.assembly.services.decryption))
        let exchange = PageExchange(
            sender: sender, account: account, writer: writer, settlement: settlement, anomalies: RoomAnomalies(kinds: kinds), time: time)
        let focus = ContextLoader(sender: sender, account: account, readers: readers, writer: writer, settlement: settlement, time: time)
        let threads = ThreadLoader(
            sender: sender, account: account, readers: readers, writer: writer, settlement: settlement, time: time,
            route: context.access.dataCore.threads)
        return PaginationController(exchange: exchange, readers: readers, focus: focus, threads: threads)
    }
}
