import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// The timer that asks this account's other devices again for keys an earlier request did not bring (EI 1.22, the audit's
/// B-4), over a unit store whose own devices can answer and a manual clock that also tells the homeserver's time. Before,
/// a request that went unanswered, or failed while offline, was never asked again unless a new message of its session
/// arrived, which never happens for old history.
@Suite(.serialized, .scratchDirectory)
struct KeyRequestRetriesTests {
    /// A request that went out unanswered, one that could not be sent, and one whose intent ended before it went out are
    /// each asked again 1 hour after the timer first saw them (not at once: a row from before the upgrade counts as asked
    /// at that first sight), then 6 and 24 hours after each ask, and never again; after the last ask no timer is left.
    @Test(arguments: [KeyRequestRetriesTests.Settled.sent, .cancelled, .pendingWithoutIntent])
    func aSettledRequestIsAskedAgainAtOneSixAndTwentyFourHoursThenNever(_ settled: Settled) async throws {
        // Arrange
        let world = try await RetryWorld.make()
        let session = try await world.waiting(reason: 1, request: settled)
        let timer = await world.start()

        // Act
        let atStart = timer.asks
        let offsets: [Duration] = [.seconds(3_599), .seconds(1), .seconds(6 * 3_600 - 1), .seconds(1), .seconds(24 * 3_600 - 1), .seconds(1), .seconds(72 * 3_600)]
        var seen: [Int] = []
        for offset in offsets {
            await world.time.advance(by: offset)
            await world.time.settle()
            try await world.markSent(session)
            await world.time.settle()
            seen.append(timer.asks.count)
        }
        let sleepersAfter = world.time.sleeperCount
        let row = try await world.request(session)
        await timer.stop()

        // Assert
        #expect(atStart.isEmpty)
        #expect(seen == [0, 1, 1, 2, 2, 3, 3])
        #expect(timer.asks.allSatisfy { $0 == [session] })
        #expect(row.asks == 3)
        #expect(sleepersAfter == 0, "a timer is left after the last ask")
    }

    /// A message waits ("Waiting for this message…", read as `askingOtherDevices`) only through its session's first request
    /// and answer window; the timer's later asks go on silently (the lead's decision of 2026-11-17 on the owner's report:
    /// waiting ends). A sender that never answers (the request went out) and a device that is gone (no device could be
    /// asked, the request cancelled) are asked again an hour and a day later, each ask's intent live, and the message reads
    /// as its own reason every time; a first request with a live intent still reads as asked for. Before, every ask again
    /// turned the row back to "Asking your other devices for this message's key…" for its two minutes.
    @Test(arguments: [KeyRequestRetriesTests.Settled.sent, .cancelled])
    func theLaterAsksGoOnSilently(_ settled: Settled) async throws {
        // Arrange
        let world = try await RetryWorld.make()
        let session = try await world.waiting(reason: StoredReason.keyNotYetReceivedCode, request: settled)
        let event = try EventNid(world.lastEvent)
        let first = try await world.waiting(reason: StoredReason.keyNotYetReceivedCode, request: settled)
        let firstEvent = try EventNid(world.lastEvent)
        let timer = await world.start()

        // Act
        var read: [String] = []
        for offset: Duration in [.seconds(3_600), .seconds(6 * 3_600), .seconds(24 * 3_600)] {
            await world.time.advance(by: offset)
            await world.time.settle()
            read.append(try await world.shown(event))
            try await world.markSent(session)
            await world.time.settle()
        }
        try await world.asFirstRequest(first)
        let firstRead = try await world.shown(firstEvent)
        let asked = try await world.request(session).asks
        await timer.stop()

        // Assert
        #expect(asked == 3, "the session was not asked again three times: the test did not reach the later asks")
        #expect(read == ["keyNotYetReceived", "keyNotYetReceived", "keyNotYetReceived"], "a later ask reads as asked for: \(read)")
        #expect(firstRead == "asking(keyNotYetReceived)", "a first request with a live intent does not wait: \(firstRead)")
    }

    /// One person leaves the app open for a day; another quits and reopens it ten times in that day, every 2 hours 24
    /// minutes. Both ask the session again the same number of times, at the same steps.
    @Test func quittingAndReopeningTenTimesADayAsksNoMoreThanLeavingItOpen() async throws {
        // Arrange
        let open = try await RetryWorld.make()
        let openSession = try await open.waiting(reason: 1, request: .sent)
        let reopened = try await RetryWorld.make()
        let reopenedSession = try await reopened.waiting(reason: 1, request: .sent)

        // Act
        let timer = await open.start()
        try await open.run(for: .seconds(24 * 3_600), session: openSession)
        await timer.stop()
        let openAsks = timer.asks.count
        var reopenedAsks = 0
        for _ in 0..<10 {
            let launch = await reopened.start()
            try await reopened.run(for: .seconds(8_640), session: reopenedSession)
            await launch.stop()
            reopenedAsks += launch.asks.count
        }

        // Assert
        #expect(openAsks == 2)
        #expect(reopenedAsks == openAsks)
    }

    /// A session whose messages were sent before this device existed is not on this pace: its request is asked once, and
    /// no timer is held for it.
    @Test func aSessionSentBeforeThisDeviceIsNotAskedAgain() async throws {
        // Arrange
        let world = try await RetryWorld.make()
        _ = try await world.waiting(reason: 2, request: .sent)
        let timer = await world.start()

        // Act
        await world.time.advance(by: .seconds(48 * 3_600))
        await world.time.settle()
        let sleepers = world.time.sleeperCount
        await timer.stop()

        // Assert
        #expect(timer.asks.isEmpty)
        #expect(sleepers == 0)
    }

    /// With 25 sessions due at once, one tick asks 20 of them, the most urgent first, and the next tick, a minute later, the
    /// other 5.
    @Test func oneTickAsksAtMostTwentySessions() async throws {
        // Arrange
        let world = try await RetryWorld.make()
        var sessions: [FabricCore.MegolmSessionId] = []
        for _ in 0..<25 {
            sessions.append(try await world.waiting(reason: 1, request: .sent))
        }
        let timer = await world.start()

        // Act
        await world.time.advance(by: .seconds(3_600))
        await world.time.settle()
        let first = timer.asks
        await world.time.advance(by: KeyRequestPace.tickSpacing - .seconds(1))
        await world.time.settle()
        let beforeSpacing = timer.asks.count
        await world.time.advance(by: .seconds(1))
        await world.time.settle()
        await timer.stop()

        // Assert
        #expect(first.map(\.count) == [20])
        #expect(beforeSpacing == 1)
        #expect(timer.asks.map(\.count) == [20, 5])
        #expect(Set(timer.asks.flatMap { $0 }) == Set(sessions))
    }

    /// An account with nothing waiting holds no timer: the app at rest does nothing.
    @Test func nothingWaitingHoldsNoTimer() async throws {
        // Arrange
        let world = try await RetryWorld.make()

        // Act
        let timer = await world.start()
        let sleepers = world.time.sleeperCount
        await timer.stop()

        // Assert
        #expect(sleepers == 0)
        #expect(timer.asks.isEmpty)
    }

    /// How a test's request settled.
    enum Settled: String, Sendable, CaseIterable, CustomTestStringConvertible {
        /// Sent and unanswered.
        case sent
        /// Could not be sent (offline until its retries ran out).
        case cancelled
        /// Pending, its intent ended before it went out.
        case pendingWithoutIntent

        /// The stored state.
        var state: Int64 {
            switch self {
            case .sent: 2
            case .cancelled: 4
            case .pendingWithoutIntent: 1
            }
        }

        /// The case's name in the test report.
        var testDescription: String { rawValue }
    }
}

/// A unit store whose own devices can answer, a manual clock, and the timer over them.
private final class RetryWorld: Sendable {
    /// The store.
    let unit: DecryptionUnit
    /// The clock.
    let time: ManualTimeSource
    /// The reader pool.
    let readers: ReaderPool
    /// Event IDs handed out.
    private let events = Mutex<Int64>(9_000)

    /// A world from its parts.
    private init(unit: DecryptionUnit, time: ManualTimeSource, readers: ReaderPool) {
        self.unit = unit
        self.time = time
        self.readers = readers
    }

    /// A new world.
    static func make() async throws -> RetryWorld {
        let unit = try await KeySharingTests.ownDevices()
        return RetryWorld(unit: unit, time: ManualTimeSource(), readers: try unit.unit.bound.fixture.readers())
    }

    /// A new session with one message undecryptable for `reason` and its request settled as `request`, as the decryption
    /// service and the request's intent leave them; `asked_at` empty, as a row the timer has not seen yet.
    func waiting(reason: Int64, request: KeyRequestRetriesTests.Settled) async throws -> FabricCore.MegolmSessionId {
        let session = try MegolmSessionIdText.of(try Megolm.newOutbound())
        let event = events.withLock { next in
            next += 1
            return next
        }
        let room = unit.room
        try await unit.write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(UndecryptableRow.insert, Parameters(event, nid, session.rawValue, reason), effect: .bookkeeping)
            try txn.execute(RequestRow.insert, Parameters(session.rawValue, "req-\(event)", nid, request.state), effect: .bookkeeping)
        }
        return session
    }

    /// The event of the newest message `waiting` made.
    var lastEvent: Int64 {
        events.withLock { $0 }
    }

    /// What the window reads for `event` (`DecryptedPayloadReader`): its stored reason, under `asking(…)` while its key is
    /// shown as asked for.
    func shown(_ event: EventNid) async throws -> String {
        try await unit.read { snapshot throws(StoreFailure) in
            switch try DecryptedPayloadReader().read(event, in: snapshot) {
            case .undecryptable(.askingOtherDevices(let stored)): "asking(\(stored))"
            case .undecryptable(let reason): "\(reason)"
            case .decrypted: "decrypted"
            case .noRecord: "noRecord"
            }
        }
    }

    /// Makes `session`'s request, opened again by the timer with its intent live, read as the session's first request.
    func asFirstRequest(_ session: FabricCore.MegolmSessionId) async throws {
        try await unit.write { txn throws(StoreFailure) in try txn.execute(FirstAsk.update, session.rawValue, effect: .bookkeeping) }
    }

    /// Marks the request of `session` sent when the timer opened it again, as its intent does after its wait.
    func markSent(_ session: FabricCore.MegolmSessionId) async throws {
        try await unit.write { txn throws(StoreFailure) in try txn.execute(MarkSent.update, session.rawValue, effect: .bookkeeping) }
    }

    /// The stored request of `session`.
    func request(_ session: FabricCore.MegolmSessionId) async throws -> StoredAsks {
        try await unit.read { snapshot throws(StoreFailure) in
            guard let row = try snapshot.query(AsksQuery.bySession, session.rawValue).first else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no request row"))
            }
            return row
        }
    }

    /// Advances the clock by `duration` in half-hour steps, marking a request the timer opened again as sent after each.
    func run(for duration: Duration, session: FabricCore.MegolmSessionId) async throws {
        var left = duration
        while left > .zero {
            let step = min(left, .seconds(1_800))
            await time.advance(by: step)
            await time.settle()
            try await markSent(session)
            await time.settle()
            left -= step
        }
    }

    /// Starts a timer, a launch's, and settles until it parked after its first tick.
    func start() async -> RetryTimer {
        let timer = RetryTimer()
        let unit = unit.unit
        let retries = KeyRequestRetries(
            device: unit.own, creator: self.unit.creator, policy: .ownDevices, homeserver: FollowingHomeserver(mac: time.mac),
            writer: unit.bound.writer, readers: readers, feed: unit.feed, time: time.timeSource,
            observer: { sessions in timer.recorded.withLock { $0.append(sessions) } })
        let running = time.activity.root("test.keyRequestRetries") { () async -> Void in try? await retries.run() }
        timer.task.withLock { $0 = running }
        await time.settle()
        return timer
    }
}

/// The homeserver's clock as the manual Mac clock tells it.
private struct FollowingHomeserver: HomeserverClock {
    /// The Mac clock following the manual continuous clock.
    let mac: MacClock

    /// Its time.
    func now() -> Knowledge<ServerInstant> {
        .known(mac.now())
    }
}

/// A running timer and what it asked.
private final class RetryTimer: Sendable {
    /// The timer's task.
    let task = Mutex<Task<Void, Never>?>(nil)
    /// Each tick's asks, in order.
    let recorded = Mutex<[[FabricCore.MegolmSessionId]]>([])

    /// Each tick's asks so far.
    var asks: [[FabricCore.MegolmSessionId]] { recorded.withLock { $0 } }

    /// Stops the timer and waits for it.
    func stop() async {
        let running = task.withLock { $0 }
        running?.cancel()
        await running?.value
    }
}

/// A request's pace columns.
private struct StoredAsks: SQLRowDecodable, Sendable {
    /// `asks`.
    let asks: Int64
    /// `asked_at`.
    let askedAt: Int64?

    /// Decodes `asks, asked_at`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        asks = try row.int64(0)
        askedAt = try row.optionalInt64(1)
    }
}

/// An undecryptable message: event, room, session, reason.
private enum UndecryptableRow: StoreStatement {
    /// The insert.
    case insert

    /// Event, room, session and reason.
    typealias Bindings = Parameters<Int64, RoomNid, String, Int64>

    /// The SQL: background priority, as the decryption service records a message of a room not shown.
    var sql: StaticString {
        """
        INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
        VALUES (?1, ?2, ?3, 1, ?4, NULL, 4, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A key request, with no intent and no ask recorded.
private enum RequestRow: StoreStatement {
    /// The insert.
    case insert

    /// Session, request ID, room and state.
    typealias Bindings = Parameters<String, String, RoomNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO key_request (session_id, request_id, room_nid, state, intent_id) VALUES (?1, ?2, ?3, ?4, NULL)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A request the timer opened again, marked sent, as its intent leaves it.
private enum MarkSent: StoreStatement {
    /// The update.
    case update

    /// The session.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE key_request SET state = 2, intent_id = NULL WHERE session_id = ?1 AND state = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The pace columns of one request.
private enum AsksQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The columns.
    typealias Row = StoredAsks

    /// The SQL.
    var sql: StaticString { "SELECT asks, asked_at FROM key_request WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A request read as the session's first: no ask again counted.
private enum FirstAsk: StoreStatement {
    /// The update.
    case update

    /// The session.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE key_request SET asks = 0 WHERE session_id = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
