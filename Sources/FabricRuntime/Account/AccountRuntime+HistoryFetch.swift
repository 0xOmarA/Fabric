internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricStore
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

    /// The lease's reading of the public rooms anyone may read without joining (owner 2026-11-22), app only, on the same
    /// switch as the history fetch: the lease's writer and `PaginationController`, a directory reader of the account, the
    /// coordinator's quiet signal.
    nonisolated func publicHistoryLoop() -> PublicHistoryLoop {
        let sender = environment.network.sender
        let control = environment.network.control
        let time = environment.time
        let account = account
        let writer = writer
        let directory = DirectoryReader(device: context.own, sender: sender)
        let parts = PublicHistoryParts(
            readers: readers,
            write: { origin, body throws(StoreFailure) in
                let instant = time.continuousNow
                return try await writer.write(origin, context: CommitContext(attention: .none, now: instant, receivedAt: instant), body).value
            },
            list: { () async throws(NetworkFailure) in try await directory.worldReadableRooms().map(\.id) },
            directory: directory,
            account: context.user,
            paging: { demand in
                guard case .current(let controller) = self.leaseScoped(PaginationController.self, build: { self.paginationController(sender: sender, time: time) })
                else {
                    return nil
                }
                return await controller.paginate(demand)
            },
            quiet: { await control.untilForegroundQuiet(of: account) })
        return PublicHistoryLoop(reading: PublicHistoryReading(parts: parts), time: time)
    }
}
