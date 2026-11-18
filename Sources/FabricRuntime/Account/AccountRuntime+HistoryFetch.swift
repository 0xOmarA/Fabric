internal import FabricCore
internal import FabricE2EE
internal import FabricSync

extension AccountRuntime {
    /// The lease's history fetch for search (`docs/research/search-coverage.md` 2.2), app only: the lease's own
    /// `PaginationController` (the one the window's timelines use, so the two never page a room at once), the
    /// coordinator's quiet signal for this account, this Mac's power, and the homeserver's time for the age bands (zero
    /// while unknown, which puts every room in the first band, ordered by use).
    nonisolated func historyFetchLoop() -> HistoryFetchLoop {
        let sender = environment.network.sender
        let control = environment.network.control
        let time = environment.time
        let account = account
        let clock = context.homeserverClock
        let parts = HistoryFetchParts(
            readers: readers,
            paging: { demand in
                guard case .current(let controller) = self.leaseScoped(PaginationController.self, build: { self.paginationController(sender: sender, time: time) })
                else {
                    return nil
                }
                return await controller.paginate(demand)
            },
            quiet: { await control.untilForegroundQuiet(of: account) },
            power: SystemHistoryFetchPower(), time: time,
            serverNow: {
                if case .known(let instant) = clock.now() {
                    return instant
                }
                return ServerInstant(milliseconds: 0)
            })
        return HistoryFetchLoop(fetch: HistoryFetch(parts: parts), wakeups: owner.drainWakeups, time: time)
    }
}
