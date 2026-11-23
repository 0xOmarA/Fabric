internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync
internal import FabricWork

extension AccountRuntime {
    /// The lease's history sync (`HistoryFetch`), app only: the lease's own `PaginationController` (the one the window's
    /// timelines use, so the two never page a room at once), this Mac's power, the free space of the account's volume, the
    /// connection's cost, the lease's progress board, and the account's commands for member lists.
    nonisolated func historyFetchLoop() -> HistoryFetchLoop {
        let sender = environment.network.sender
        let time = environment.time
        let commands = submitter
        let parts = HistoryFetchParts(
            readers: readers,
            paging: { demand in
                guard case .current(let controller) = self.leaseScoped(PaginationController.self, build: { self.paginationController(sender: sender, time: time) })
                else {
                    return nil
                }
                return await controller.paginate(demand)
            },
            power: SystemHistoryFetchPower(), disk: SystemHistoryFetchDisk(folder: context.store.paths.directory), network: environment.historyNetwork,
            time: time, board: historySync,
            loadMembers: { room in
                // The same command the member list submits when it is opened (`AccountMemberLoading`): a read, which nobody
                // else sees.
                do {
                    _ = try await commands.submit(try Command(LoadMembersCommand(room: room), lane: .independent, origin: .ui))
                } catch {
                    Log.search.error("the history sync's request for a room's members was not recorded: \(cases: error)")
                }
            })
        return HistoryFetchLoop(fetch: HistoryFetch(parts: parts), wakeups: owner.drainWakeups, time: time)
    }
}
