internal import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricStore
internal import FabricSync
internal import FabricWork

extension AccountRuntime {
    /// Settings retries both kinds of stop: the persisted no-progress gap and the scheduler's account-local failure.
    package nonisolated func retryHistory(in rooms: [RoomId]) async {
        guard case .current(let controller) = leaseScoped(PaginationController.self, build: {
            paginationController(sender: environment.network.sender, time: environment.time)
        }) else { return }
        for room in rooms {
            do {
                try await controller.retryUnavailableHistory(in: room)
                historySync.retry(room)
            } catch {
                Log.search.error("could not reopen a failed history gap: \(cases: error)")
            }
        }
    }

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
            power: environment.historyPower, disk: environment.historyDisk ?? SystemHistoryFetchDisk(folder: context.store.paths.directory), network: environment.historyNetwork,
            time: time, board: historySync,
            notificationPages: LedgerGapFillWorkSource.scheduledGaps,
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
            quiet: { await control.untilForegroundQuiet(of: account) },
            joinedDone: { [historySync] in (try? await historySync.progress().state) == .complete })
        return PublicHistoryLoop(reading: PublicHistoryReading(parts: parts, board: publicReading, clock: OpenedClock.continuous(of: time)), time: time)
    }
}
