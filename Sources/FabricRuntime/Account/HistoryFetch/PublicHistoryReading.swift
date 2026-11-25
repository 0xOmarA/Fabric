package import FabricCore
package import FabricStore
package import FabricSync
package import FabricAPI
internal import os
internal import Synchronization

/// The public rooms of the account's server that it reads without joining (owner 2026-11-22, question 5), so search
/// covers them too.
///
/// The Matrix specification lets anyone read the whole history of a room whose history visibility is `world_readable`;
/// any other public room refuses someone outside it, an encrypted one gives nothing an outsider can decrypt, and the
/// server's own search covers joined rooms only. So one pass:
///
/// | Step | How |
/// |------|-----|
/// | Waits for the joined conversations | It pages nothing until the history sync of the joined conversations is complete (`HistorySyncState.complete`: each one done or failed), so the conversations the person is in always come first; a pass a search asked for (`PublicReadingBoard`) does not wait. |
/// | Lists | The whole directory of the account's own server, keeping the rooms whose history anyone may read, spaces left out, at most `roomLimit`. |
/// | Opens | A listed room the store does not know: its state and the token above its newest event are read, and it is stored as `outsider` (`OutsiderRooms.open`); an encrypted one is left out. A room the account joined, left or was invited to is never touched. |
/// | Refreshes | A stored outsider room gets a gap above its newest stored event, once per pass, so new messages come down with the next page. |
/// | First round | Each outsider room gets its newest page, then the board hears the round ended, so a search waiting for it finds what the rooms hold now (OWNER-5). |
/// | Pages | Each outsider room is paged to its beginning through the lease's `PaginationController` (`historyFetch`), one page at a time, each after the app's own requests are done. |
///
/// Nothing another person can see happens: every request is a GET, and the rooms send nothing (`OutsiderRooms`).
///
/// ```swift
/// let reading = PublicHistoryReading(parts: parts)
/// switch await reading.pass() { case .done: wait(refreshInterval); case .deferred: wait(retryInterval); case .cancelled: return }
/// ```
package final class PublicHistoryReading: Sendable {
    /// The most rooms read without joining: a directory of thousands is listed, and the first ones the server lists kept.
    package static let roomLimit = 200
    /// How long a finished pass waits before the next one refreshes the rooms.
    package static let refreshInterval = Duration.seconds(3_600)
    /// How long a pass that waited for the joined conversations waits before trying again.
    package static let retryInterval = Duration.seconds(300)

    /// What the reading works with.
    private let parts: PublicHistoryParts
    /// Where searches ask for a pass and wait for its first round.
    package let board: PublicReadingBoard
    /// The clock refreshes are timed on.
    private let clock: OpenedClock?
    /// When each room was last refreshed, on `clock`.
    private let refreshed = Mutex<[RoomId: Duration]>([:])

    /// A reading over `parts`, asked through `board`, timing refreshes on `clock`.
    package init(parts: PublicHistoryParts, board: PublicReadingBoard = PublicReadingBoard(running: false), clock: OpenedClock? = nil) {
        self.parts = parts
        self.board = board
        self.clock = clock
    }

    /// One pass: list, open, refresh, give every room its newest page (the first round), then page to the beginning;
    /// unless joined conversations still wait for their history and no search asked for it.
    package func pass() async -> PublicHistoryPass {
        let asked = board.passStarts()
        let board = board
        let result = await read(asked: asked) { board.roundEnded() }
        board.roundEnded()
        return result
    }

    /// The pass; `roundEnded` once every room got its newest page.
    private func read(asked: Bool, roundEnded: () -> Void) async -> PublicHistoryPass {
        if !asked {
            guard await joinedHistoryDone() else {
                return .deferred
            }
        }
        var listed: [RoomId] = []
        do {
            listed = Array(try await parts.list().prefix(Self.roomLimit))
        } catch {
            Log.search.notice("public rooms: the directory could not be read: \(cases: error)")
        }
        let stored: [RoomId]
        do {
            stored = try await parts.readers.read { snapshot throws(StoreFailure) in try OutsiderRooms.stored(in: snapshot) }.value
        } catch {
            Log.search.error("public rooms: the stored ones could not be read: \(cases: error)")
            return .done
        }
        for room in listed where !stored.contains(room) {
            guard await parts.quiet() else {
                return .cancelled
            }
            await open(room)
        }
        for room in stored where !asked || !isFresh(room) {
            guard await parts.quiet() else {
                return .cancelled
            }
            await refresh(room)
        }
        let rooms: [RoomId]
        do {
            rooms = try await parts.readers.read { snapshot throws(StoreFailure) in try OutsiderRooms.stored(in: snapshot) }.value
        } catch {
            return .done
        }
        for room in rooms {
            guard await pageOnce(room) != nil else {
                return .cancelled
            }
        }
        roundEnded()
        for room in rooms {
            guard await page(room) else {
                return .cancelled
            }
        }
        return .done
    }

    /// Whether `room` was refreshed within `PublicReadingBoard.freshFor`.
    private func isFresh(_ room: RoomId) -> Bool {
        guard let clock, let last = refreshed.withLock({ $0[room] }) else {
            return false
        }
        return clock.elapsed() - last < PublicReadingBoard.freshFor
    }

    /// One page of `room`, when its stored history has a gap to fill; nil when cancelled.
    private func pageOnce(_ room: RoomId) async -> PaginationResult? {
        guard await parts.quiet() else {
            return nil
        }
        return await parts.paging(.historyFetch(room))
    }

    /// Whether the history sync of the joined conversations is complete (each one done or failed).
    private func joinedHistoryDone() async -> Bool {
        await parts.joinedDone()
    }

    /// Reads `room`'s state and newest token and stores it as read without joining.
    private func open(_ room: RoomId) async {
        let trace = TraceID.random()
        do {
            let issuedAt = try await parts.readers.read { _ throws(StoreFailure) in () }.version.commitSeq
            let state = try await parts.directory.outsiderState(room, trace: trace)
            guard let newest = try await parts.directory.outsiderHistory(room, from: nil, limit: 1, trace: trace).newest else {
                return
            }
            let account = parts.account
            let opening = try await parts.write(.pagination(trace, .searchBackfill)) { txn throws(StoreFailure) in
                try OutsiderRooms.open(room, newest: newest, state: state, issuedAt: issuedAt, account: account, in: &txn)
            }
            Log.search.info("public rooms: a room read without joining: \(cases: opening)")
        } catch let failure as NetworkFailure {
            Log.search.notice("public rooms: a room could not be read: \(cases: failure)")
        } catch {
            Log.search.error("public rooms: a room could not be stored: \(cases: error)")
        }
    }

    /// Puts a gap above what is stored of `room`, so its new messages come down.
    private func refresh(_ room: RoomId) async {
        let trace = TraceID.random()
        do {
            guard let newest = try await parts.directory.outsiderHistory(room, from: nil, limit: 1, trace: trace).newest else {
                return
            }
            _ = try await parts.write(.pagination(trace, .searchBackfill)) { txn throws(StoreFailure) in
                try OutsiderRooms.refresh(room, newest: newest, in: &txn)
                return nil
            }
            if let clock {
                refreshed.withLock { $0[room] = clock.elapsed() }
            }
        } catch let failure as NetworkFailure {
            Log.search.notice("public rooms: a room could not be refreshed: \(cases: failure)")
        } catch {
            Log.search.error("public rooms: a refresh could not be stored: \(cases: error)")
        }
    }

    /// Pages `room` until nothing is left to page now; false when cancelled.
    private func page(_ room: RoomId) async -> Bool {
        while true {
            guard await parts.quiet() else {
                return false
            }
            guard let result = await parts.paging(.historyFetch(room)) else {
                return false
            }
            switch result {
            case .paged:
                continue
            case .nothingToFill, .unavailable, .failing, .storeFailed, .focused, .focusedDate, .threadFailing, .threadNotStarted:
                return true
            }
        }
    }
}

/// How a pass ended.
package enum PublicHistoryPass: Sendable, Equatable {
    /// Every listed room is stored and paged as far as it can be now.
    case done
    /// Joined conversations still wait for their history; nothing was read.
    case deferred
    /// The lease ended or the task was cancelled.
    case cancelled
}

/// What the reading works with: the lease's readers, writer and pagination, the directory reader, the coordinator's quiet
/// signal.
package struct PublicHistoryParts: Sendable {
    /// Snapshots.
    let readers: ReaderPool
    /// Commits one transaction with an origin.
    let write: @Sendable (CommitOrigin, @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> OutsiderRooms.Opening?) async throws(StoreFailure)
        -> OutsiderRooms.Opening?
    /// The rooms of the directory whose history anyone may read, in the server's order.
    let list: @Sendable () async throws(NetworkFailure) -> [RoomId]
    /// The outsider reads.
    let directory: DirectoryReader
    /// The account's user.
    let account: UserId
    /// The lease's pagination controller's `paginate`; nil once the lease ended.
    let paging: @Sendable (PaginationDemand) async -> PaginationResult?
    /// Returns once none of the app's own requests is waiting or on the wire; `false` when cancelled.
    let quiet: @Sendable () async -> Bool
    /// Whether the history sync of the joined conversations is complete.
    let joinedDone: @Sendable () async -> Bool

    /// Parts from their pieces.
    package init(
        readers: ReaderPool,
        write: @escaping @Sendable (CommitOrigin, @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> OutsiderRooms.Opening?) async throws(StoreFailure)
            -> OutsiderRooms.Opening?,
        list: @escaping @Sendable () async throws(NetworkFailure) -> [RoomId], directory: DirectoryReader, account: UserId, paging: @escaping @Sendable (PaginationDemand) async -> PaginationResult?,
        quiet: @escaping @Sendable () async -> Bool, joinedDone: @escaping @Sendable () async -> Bool
    ) {
        self.readers = readers
        self.write = write
        self.list = list
        self.directory = directory
        self.account = account
        self.paging = paging
        self.quiet = quiet
        self.joinedDone = joinedDone
    }
}

/// The reading as a supervised loop of the app's lease: a pass at once, then one an hour; a pass that found joined
/// conversations still waiting for their history tries again after five minutes. The background agent never runs it.
///
/// ```swift
/// group.addTask("owner.publicHistory") { try await supervisor.supervise { _ in PublicHistoryLoop(reading: reading, time: time) } }
/// ```
package struct PublicHistoryLoop: SupervisedLoop {
    /// `publicHistory`.
    package static let name = LoopName("publicHistory")

    /// The reading.
    private let reading: PublicHistoryReading
    /// The clocks of its waits.
    private let time: TimeSource

    /// A loop over `reading`.
    package init(reading: PublicHistoryReading, time: TimeSource) {
        self.reading = reading
        self.time = time
    }

    /// Passes until cancelled: at once, after each wait, and whenever a search asks (`PublicReadingBoard`).
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let clock = OpenedClock.continuous(of: time)
        let asks = reading.board.wakeups()
        let triggers = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sink = triggers.continuation
        let reading = reading
        _ = sink.yield(())
        await withTrackedDiscardingTaskGroup(in: time.activity) { group in
            group.addTask("publicHistory.asks") {
                for await _ in asks {
                    _ = sink.yield(())
                }
            }
            var due: Duration?
            for await _ in triggers.stream {
                let wait: Duration
                switch await reading.pass() {
                case .done: wait = PublicHistoryReading.refreshInterval
                case .deferred: wait = PublicHistoryReading.retryInterval
                case .cancelled:
                    group.cancelAll()
                    return
                }
                liveness.progressed()
                let next = clock.elapsed() + wait
                guard due.map({ next < $0 || clock.elapsed() >= $0 }) ?? true else {
                    continue
                }
                due = next
                group.addTask("publicHistory.wait") {
                    do {
                        try await clock.sleep(for: wait)
                    } catch {
                        return
                    }
                    _ = sink.yield(())
                }
            }
            group.cancelAll()
        }
    }
}
