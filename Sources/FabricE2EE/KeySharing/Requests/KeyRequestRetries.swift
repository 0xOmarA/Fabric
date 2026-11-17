package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// The owner's timer that asks this account's other devices again for keys their earlier answer did not bring (EI 1.22,
/// the audit's B-4), at the pace `KeyRequestPace` sets.
///
/// A settled request is one that went out and is no longer awaited (`sent`), one that could not be sent (`cancelled`), or
/// one whose intent ended before it went out (`pending` with no live intent), for a session still unreadable as
/// `keyNotYetReceived` or `ratchetedPastIndex`. Its first sight is stamped in `key_request.asked_at` (homeserver time); a
/// request that is due again is set aside (`cancelled`, `asks` + 1, `asked_at` now) and opened anew through
/// `KeyRequests.ensure`, which sends a new request ID to the own devices this Mac trusts after its usual 10-second wait.
/// Rows of an upgraded store have no `asked_at` and are stamped at the first pass, so they count as asked at the first
/// launch after the upgrade and are never asked all at once.
///
/// It reads the settled requests after every commit that marks `decryption` (a request sent or ended, a message recorded
/// undecryptable or decrypted) and at its own next due time, and writes in one `.job` transaction per tick. While nothing
/// is due or waits to be stamped, and once every request took its last step, it holds no timer. While this Mac cannot
/// ask (unverified, or no other trusted own device), it asks nothing and holds no timer: becoming verified asks again by
/// itself (`KeyReRequests`).
///
/// ```swift
/// let retries = KeyRequestRetries(device: own, creator: creator, policy: .ownDevices, homeserver: clock, writer: writer,
///                                  readers: readers, feed: feed, time: time)
/// group.addTask { try await retries.run() }   // cancelled with the lease
/// ```
package actor KeyRequestRetries {
    /// The origin of the timer's transactions.
    package static let job = JobName("e2ee.keyRequestRetries")
    /// The commits after which the settled requests are read again.
    private static let interest: Set<InputKind> = [.decryption]

    /// This device.
    private let device: OwnDevice
    /// Opens the requests again.
    private let requests: KeyRequests
    /// Whether this composition sends key requests at all.
    private let runs: Bool
    /// The homeserver's clock the stored times are on.
    private let homeserver: any HomeserverClock
    /// The owner's writer.
    private let writer: FencedWriter
    /// The owner's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// The continuous clock the waits are measured on.
    private let clock: OpenedClock
    /// The same clock as `ContinuousClock` instants: the `now` of the timer's transactions.
    private let instants: ContinuousReading
    /// The activity the timer's tasks are counted in.
    private let activity: Activity
    /// Wakes the loop after a relevant commit.
    private let signal = WakeSignal()
    /// Told of every tick's asks (tests).
    private let observer: (@Sendable ([MegolmSessionId]) -> Void)?
    /// When this timer last asked; the next ask waits `KeyRequestPace.tickSpacing` from it, whatever commits come between.
    private var lastAsk: ClockReading?

    /// A timer asking for `device` through `creator`'s intents under `policy`, stamping on `homeserver`, committing through
    /// `writer`, reading through `readers`, woken by `feed` and sleeping on `time`'s continuous clock; `observer` is told of
    /// each tick's asks.
    package init(
        device: OwnDevice, creator: IntentCreator, policy: KeyRequestPolicy, homeserver: any HomeserverClock, writer: FencedWriter,
        readers: ReaderPool, feed: ChangeFeed, time: TimeSource, observer: (@Sendable ([MegolmSessionId]) -> Void)? = nil
    ) {
        self.device = device
        requests = KeyRequests(device: device, creator: creator, policy: policy)
        runs = policy == .ownDevices && creator.registers(RequestKeyKind.self)
        self.homeserver = homeserver
        self.writer = writer
        self.readers = readers
        self.feed = feed
        clock = .continuous(of: time)
        instants = ContinuousReading(time.continuous)
        activity = time.activity
        self.observer = observer
    }

    /// Runs until the calling task is cancelled (the lease ends); throws when the store fails, `fenced` included.
    package func run() async throws(StoreFailure) {
        guard runs else {
            return
        }
        let subscription = feed.subscribe(Self.interest)
        let end = await withTrackedTaskGroup(in: activity, of: RequestRetriesEnd.self) { group in
            group.addTask("keyRequestRetries.commits") {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    self.signal.notify()
                }
                return .stopped
            }
            group.addTask("keyRequestRetries.loop") {
                await self.loop()
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
        if case .failed(let failure) = end {
            throw failure
        }
    }

    /// Ticks and waits until cancelled or the store fails.
    private func loop() async -> RequestRetriesEnd {
        while !Task.isCancelled {
            let generation = signal.generation
            let wait: Duration?
            do {
                wait = try await tick()
            } catch {
                Log.crypto.error("key request retries stopped: \(cases: error)")
                return .failed(error)
            }
            if let wait {
                _ = await clock.wait(until: clock.now.advanced(by: wait), or: signal, since: generation)
            } else {
                await signal.wait(since: generation)
            }
        }
        return .stopped
    }

    /// Stamps the requests seen settled for the first time, asks again those due now (at most `perTick`), and returns how
    /// long to wait before the next tick with no commit in between, nil when nothing is due later.
    private func tick() async throws(StoreFailure) -> Duration? {
        guard case .known(let now) = homeserver.now() else {
            return nil
        }
        let tracked = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(SettledRequests.read, NoBindings()) }.value
        let settled = tracked.filter(\.settled)
        let unstamped = settled.filter { $0.askedAt == nil }
        let due = settled.filter { request in
            guard let askedAt = request.askedAt, let due = KeyRequestPace.due(asks: request.asks, askedAt: askedAt) else {
                return false
            }
            return due <= now
        }
        .sorted { ($0.priority, $0.askedAt?.milliseconds ?? 0, $0.session) < ($1.priority, $1.askedAt?.milliseconds ?? 0, $1.session) }
        let reading = clock.now
        let spacingLeft: Duration? = lastAsk.map { last in reading.duration(to: last.advanced(by: KeyRequestPace.tickSpacing)) }.flatMap { $0 > .zero ? $0 : nil }
        let chosen = spacingLeft == nil ? Array(due.prefix(KeyRequestPace.perTick)) : []
        guard !unstamped.isEmpty || !chosen.isEmpty else {
            if let spacingLeft, !due.isEmpty {
                return spacingLeft
            }
            return Self.nextWait(tracked, now: now)
        }
        let device = self.device
        let requests = self.requests
        let instant = instants.now
        let asked = try await writer.write(.job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)) {
            txn throws(StoreFailure) -> [MegolmSessionId]? in
            for request in unstamped {
                try txn.execute(RequestStamp.firstSeen, Parameters(now.milliseconds, request.session), effect: .bookkeeping)
            }
            guard !chosen.isEmpty else {
                return []
            }
            guard try KeyReRequests.canAsk(device, in: txn) else {
                return nil
            }
            var asked: [MegolmSessionId] = []
            for request in chosen {
                guard let session = try? MegolmSessionId(request.session), case .interned(let room) = try txn.identifier(of: request.room) else {
                    continue
                }
                try txn.execute(
                    RequestSetAside.askAgain, Parameters(now.milliseconds, request.session),
                    effect: try KeyRequestStore.waitingRows(of: [request.session], in: txn))
                if try requests.ensure(session, room: room, roomNid: request.room, in: &txn) {
                    asked.append(session)
                }
            }
            return asked
        }.value
        guard let asked else {
            Log.crypto.info("key requests due again wait: this Mac cannot ask its other devices now")
            return nil
        }
        if !chosen.isEmpty {
            lastAsk = reading
        }
        if !asked.isEmpty {
            Log.crypto.info("key requests asked again: \(asked.count, privacy: .public) sessions in this tick")
            observer?(asked)
        }
        if due.count > chosen.count {
            return spacingLeft ?? KeyRequestPace.tickSpacing
        }
        let after = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(SettledRequests.read, NoBindings()) }.value
        return Self.nextWait(after, now: now)
    }

    /// How long from `now` until the earliest of `tracked` is due, at least a tick's spacing; nil when none is due later.
    /// A settled request not stamped yet is stamped by the next tick at once. A request asked again and not settled yet
    /// (its new request waits or awaits the answer) still holds its next step's time, so the timer wakes then by itself:
    /// the end of a request's intent marks nothing the timer hears. Past that time it waits for the commit that settles it.
    private static func nextWait(_ tracked: [SettledRequest], now: ServerInstant) -> Duration? {
        var earliest: ServerInstant?
        for request in tracked {
            let due: ServerInstant?
            switch (request.askedAt, request.settled) {
            case (.some(let askedAt), true): due = KeyRequestPace.due(asks: request.asks, askedAt: askedAt)
            case (.some(let askedAt), false): due = KeyRequestPace.due(asks: request.asks, askedAt: askedAt).flatMap { $0 > now ? $0 : nil }
            case (.none, true): due = now
            case (.none, false): due = nil
            }
            if let due, earliest.map({ due < $0 }) ?? true {
                earliest = due
            }
        }
        guard let earliest else {
            return nil
        }
        return max(now.duration(to: earliest), KeyRequestPace.tickSpacing)
    }
}

/// How the timer's loop ended.
private enum RequestRetriesEnd: Sendable {
    /// Cancelled.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}

/// One settled request of a session still unreadable for a reason another device's answer can cure.
private struct SettledRequest: SQLRowDecodable, Sendable {
    /// The session ID.
    let session: String
    /// The request's room.
    let room: RoomNid
    /// How many times the pace asked again.
    let asks: Int64
    /// When it was first seen settled or last asked again, homeserver time; nil before the timer saw it.
    let askedAt: ServerInstant?
    /// The most urgent priority of its waiting messages (`RedecryptPriority` code, lower first).
    let priority: Int64
    /// Whether it is settled: sent, cancelled, or pending with no live intent.
    let settled: Bool

    /// Decodes `session_id, room_nid, asks, asked_at, min(priority), settled`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        do {
            room = try RoomNid(try row.int64(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        asks = try row.int64(2)
        askedAt = try row.optionalInt64(3).map(ServerInstant.init(milliseconds:))
        priority = try row.int64(4)
        settled = try row.int64(5) != 0
    }
}

/// The requests the pace still has a step for, each with whether it is settled.
private enum SettledRequests: StoreQuery {
    /// The read.
    case read

    /// None.
    typealias Bindings = NoBindings
    /// One request.
    typealias Row = SettledRequest

    /// The SQL: requests with fewer than three asks again, of sessions with a message undecryptable as
    /// `keyNotYetReceived` (1) or `ratchetedPastIndex` (7); settled when sent (2) or cancelled (4), or pending (1) with no
    /// live intent (pending 1, awaiting observation 2, parked 3).
    var sql: StaticString {
        """
        SELECT k.session_id, k.room_nid, k.asks, k.asked_at, min(u.priority),
          (k.state IN (2, 4)
            OR (k.state = 1 AND NOT EXISTS (SELECT 1 FROM intent AS i WHERE i.intent_id = k.intent_id AND i.state IN (1, 2, 3))))
        FROM key_request AS k JOIN undecryptable AS u ON u.session_id = k.session_id AND u.reason IN (1, 7)
        WHERE k.asks < 3 AND k.state IN (1, 2, 4)
        GROUP BY k.session_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Stamps a request the timer sees settled for the first time.
private enum RequestStamp: StoreStatement {
    /// The stamp.
    case firstSeen

    /// The homeserver time and the session.
    typealias Bindings = Parameters<Int64, String>

    /// The SQL.
    var sql: StaticString { "UPDATE key_request SET asked_at = ?1 WHERE session_id = ?2 AND asked_at IS NULL" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets a due request aside so `KeyRequests.ensure` opens it anew, counting the ask.
private enum RequestSetAside: StoreStatement {
    /// The update.
    case askAgain

    /// The homeserver time and the session.
    typealias Bindings = Parameters<Int64, String>

    /// The SQL: state 4 (cancelled) does not stand, so the request is opened again; the open keeps `asks` and `asked_at`.
    var sql: StaticString { "UPDATE key_request SET state = 4, asks = asks + 1, asked_at = ?1 WHERE session_id = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
