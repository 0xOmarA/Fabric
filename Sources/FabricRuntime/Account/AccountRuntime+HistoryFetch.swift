internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync

extension AccountRuntime {
    /// The lease's history sync (`HistoryFetch`), app only: the lease's own `PaginationController` (the one the window's
    /// timelines use, so the two never page a room at once), this Mac's power, the free space of the account's volume, and
    /// the lease's progress board.
    nonisolated func historyFetchLoop() -> HistoryFetchLoop {
        let sender = environment.network.sender
        let time = environment.time
        let parts = HistoryFetchParts(
            readers: readers,
            paging: { demand in
                guard case .current(let controller) = self.leaseScoped(PaginationController.self, build: { self.paginationController(sender: sender, time: time) })
                else {
                    return nil
                }
                return await controller.paginate(demand)
            },
            power: SystemHistoryFetchPower(), disk: SystemHistoryFetchDisk(folder: context.store.paths.directory), time: time, board: historySync)
        return HistoryFetchLoop(fetch: HistoryFetch(parts: parts), wakeups: owner.drainWakeups, time: time)
    }
}
