package import FabricAPI
package import FabricCore
package import FabricSync
internal import FabricWork

extension AccountRuntime {
    /// The `EventLoader` of this lease (DC 8.6, 8.8): the lease's readers and writer, with DC's settlement decrypting
    /// every fetched event through the lease's own decryption service (EI 1.20, 1.22), so a reply target or thread
    /// root fetched by ID gets the reason, key request and priority it would get from sync, as a paged event does
    /// (`paginationController`). The app's timelines and thread list keep it with `leaseScoped`, so one loader serves
    /// every view of the account (its single flight and request slots are per account) and it never holds the writer
    /// of a lease that ended (PN 1.15).
    ///
    /// ```swift
    /// let loader = runtime.leaseScoped(EventLoader.self) { runtime.eventLoader(sender: sender, time: time) }
    /// ```
    package nonisolated func eventLoader(sender: any RequestSender, time: TimeSource) -> EventLoader {
        let settlement = FetchedEventSettlement(account: context.user, payloads: DecryptionPayloads(decryption: owner.assembly.services.decryption))
        return EventLoader(
            sender: sender, account: account, readers: readers, writer: writer, settlement: settlement, time: time,
            lookups: IntentCreator(kinds: owner.assembly.kinds))
    }
}
