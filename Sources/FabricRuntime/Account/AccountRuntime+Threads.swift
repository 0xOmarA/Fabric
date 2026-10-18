package import FabricAPI
package import FabricCore
package import FabricSync

extension AccountRuntime {
    /// A `ThreadLoader` over this lease (DC 8.5, threads_list.yaml): the lease's writer and readers, with DC's
    /// settlement decrypting every root and every reply bundled in it through the lease's own decryption service, as
    /// `paginationController` does for pages (EI 1.20, 1.22), so a root the thread list brings is classified and asks
    /// for its key as it would from sync. The app's threads panel (`LeaseThreads`) builds its loader here and keeps it
    /// with `leaseScoped`, so it ends with the lease and the panel's wiring cannot drift from this one.
    ///
    /// ```swift
    /// let threads = runtime.leaseScoped(ThreadLoader.self) { runtime.threadLoader(sender: sender, time: time) }
    /// ```
    package nonisolated func threadLoader(sender: any RequestSender, time: TimeSource) -> ThreadLoader {
        let settlement = FetchedEventSettlement(account: context.user, payloads: DecryptionPayloads(decryption: owner.assembly.services.decryption))
        return ThreadLoader(
            sender: sender, account: account, readers: readers, writer: writer, settlement: settlement, time: time,
            route: context.access.dataCore.threads)
    }
}
