import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricTestTime
import Foundation
import Testing

/// BB-A10 in the running owner (C15, C26, C79; backbone 5.2 `diskFull`: pause, visible, retried; PN 1.10.2): the
/// production `ProcessRuntime` owns an account whose store folder is a test-VFS world, its requests go to a
/// `MemoryHomeserver`, and every clock is one `ManualTimeSource` the test advances (docs/TESTING.md "Crash injection",
/// "Clock"). The disk fills while messages arrive; the store layer's own tests (`StorageFailureTests`) cover every
/// write of a transaction.
@Suite(.scratchDirectory)
struct DiskFullRuntimeTests {
    /// The disk fills before a response with three messages arrives: the commit fails, the account's health turns
    /// `storageUnavailable(.full)` and the sync engine waits its `mustSucceed` backoff on the manual clock, 2 s and then
    /// 4 s (jitter fixed), fetching from the same position again exactly at each deadline and not a millisecond before.
    /// Both fetches while full (each carrying more messages) fail to commit, and the stored events, the sync position and
    /// the store's files stay as they were. Once space is back and the next backoff (8 s) passed, the fetch commits:
    /// every message sent before, during and after is stored exactly once, the position moves on, and the health clears.
    @Test func storeFailuresBecomeHealthOnManualBackoffAndLoseNothing() async throws {
        // Arrange
        let rig = try await DiskFullRig.start()
        try await rig.syncBefore()

        // Act
        let run = try await rig.fillDiskDuringTraffic()
        await rig.quit()

        // Assert
        #expect(run.healthWhileFull == .storageUnavailable(.full))
        #expect(run.fetchesFromPosition == [1, 1, 2, 2, 3, 4], "fetches from s1 at each reading: \(run.fetchesFromPosition)")
        #expect(run.whileFull.first == run.whileFull.last, "the store changed while the disk was full: \(run.whileFull)")
        #expect(run.whileFull.first?.position == DiskFullRig.firstPosition)
        #expect(run.whileFull.first?.events == run.eventsBefore)
        #expect(run.placements == Array(repeating: 1, count: DiskFullRig.messages.count), "placements: \(run.placements)")
        #expect(run.positionAfter == DiskFullRig.lastPosition)
        #expect(run.healthAfter == nil)
    }
}

/// The production runtime over a `RuntimeUnit` on one manual clock, its requests answered by a `MemoryHomeserver` on
/// a clock of its own (so no long poll ends by itself), its account store's folder a test-VFS world registered before
/// the runtime opened the store.
private struct DiskFullRig {
    /// The account's user (`RuntimeUnit.signIn`).
    static let me = "@alice:fabric.test"
    /// The other member.
    static let bob = "@bob:fabric.test"
    /// The room.
    static let room = "!disk:fabric.test"
    /// The position after the first response.
    static let firstPosition = "s1"
    /// The position after the response that commits once space is back.
    static let lastPosition = "s2"
    /// Bob's messages before the disk fills.
    static let before = ["before 1", "before 2"]
    /// Bob's messages in the first response that meets the full disk.
    static let during = ["during 1", "during 2", "during 3"]
    /// Bob's messages sent while the disk stays full, one more in each fetch.
    static let stillFull = ["still full 1", "still full 2"]
    /// Every message.
    static let messages = before + during + stillFull

    /// Every clock of the runtime.
    let time: ManualTimeSource
    /// The homeserver.
    let server: MemoryHomeserver
    /// The world over the account's store folder.
    let world: SQLiteTestWorld
    /// The store.
    let store: StoreLocation
    /// The account.
    let account: AccountKey
    /// The health board.
    let board: HealthBoard
    /// The running runtime.
    let launch: PolicyLaunch

    /// Signs an account in, registers its store folder as a world and starts a process runtime that owns it.
    static func start() async throws -> DiskFullRig {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: ManualTimeSource())
        let unit = try await RuntimeUnit.make(time: time.timeSource, sender: server.sender(time: time.timeSource), syncJitter: .none)
        let registered = try await unit.signIn()
        let store = StoreLocation(root: unit.paths, account: registered.key)
        let world = try TestStorage.world(at: store.paths.directory)
        let launch = try await PolicyLaunch.start(unit, account: registered)
        return DiskFullRig(
            time: time, server: server, world: world, store: store, account: registered.key, board: unit.environment.board, launch: launch)
    }

    /// Answers the owner's first `/sync` with the room's join and the messages `before`, and returns once every tracked
    /// task waits again (the response applied, the fetch from `firstPosition` parked).
    func syncBefore() async throws {
        _ = await server.awaitRequest(.sync, count: 1)
        try answer(from: nil, with: Self.response(next: Self.firstPosition, messages: Self.before, joining: true))
        await time.settle()
    }

    /// Fills the disk, answers the parked fetch with `during`, reads health and store while full, advances to just
    /// before and exactly to each backoff deadline (answering each fetch with one more message), reads again, frees the
    /// disk, advances past the third backoff and answers the fetch with every message. Every step settles the runtime
    /// (every tracked task waits again) before it reads, so each reading is the one the stimulus leads to.
    func fillDiskDuringTraffic() async throws -> DiskFullRuntimeOutcome {
        let eventsBefore = try await reading().events
        var fetches: [Int] = []
        var sent = Self.during
        world.arm([SQLiteFaultRule(at: try nextOrdinal(), .fullUntilReleased)])
        try answer(from: Self.firstPosition, with: Self.response(next: Self.lastPosition, messages: sent, joining: false))
        await time.settle()
        let health = await board.accountProblem(of: account)
        let first = try await reading()
        fetches.append(fetchCount())
        for (backoff, message) in zip([Duration.seconds(2), .seconds(4)], Self.stillFull) {
            await time.advance(by: backoff - .milliseconds(1))
            fetches.append(fetchCount())
            await time.advance(by: .milliseconds(1))
            fetches.append(fetchCount())
            sent.append(message)
            try answer(from: Self.firstPosition, with: Self.response(next: Self.lastPosition, messages: sent, joining: false))
            await time.settle()
        }
        let last = try await reading()
        world.releaseFull()
        await time.advance(by: .seconds(8))
        fetches.append(fetchCount())
        try answer(from: Self.firstPosition, with: Self.response(next: Self.lastPosition, messages: sent, joining: false))
        await time.settle()
        return DiskFullRuntimeOutcome(
            healthWhileFull: health, fetchesFromPosition: fetches, eventsBefore: eventsBefore, whileFull: [first, last],
            placements: try await placements(of: Self.messages), positionAfter: try await reading().position,
            healthAfter: await board.accountProblem(of: account))
    }

    /// Quits the runtime.
    func quit() async {
        await launch.quit()
    }

    /// The ordinal the world's next counted call gets.
    private func nextOrdinal() throws -> SQLiteIOOrdinal {
        guard let ordinal = SQLiteIOOrdinal((world.ledger.lastOrdinal?.value ?? 0) + 1) else {
            throw DiskFullRigFailure.noOrdinal
        }
        return ordinal
    }

    /// Answers the oldest parked `/sync` from `since` (none: without one) with `response`.
    private func answer(from since: String?, with response: ServerResponse) throws {
        var answered = false
        server.update { context in
            guard let parked = context.parked(matching: .sync).first(where: { $0.request.queryValue("since") == since }) else {
                return
            }
            context.answer(parked.exchange, with: .response(response))
            answered = true
        }
        guard answered else {
            throw DiskFullRigFailure.nothingParked
        }
    }

    /// The `/sync` requests from `firstPosition` so far.
    private func fetchCount() -> Int {
        server.exchanges(matching: .sync).count { $0.request.queryValue("since") == Self.firstPosition }
    }

    /// The store as a disk-full run compares it.
    private func reading() async throws -> DiskFullReading {
        let read = try await launch.owner.readers.read { snapshot throws(StoreFailure) -> DiskFullRows in
            let position: String? =
                switch try snapshot.streamPosition() {
                case .stored(let record):
                    switch record.phase {
                    case .streaming(let token): token.rawValue
                    case .awaitingSkeleton: nil
                    }
                case .notStarted: nil
                }
            return DiskFullRows(events: try snapshot.query(DiskFullEventCount.all, NoBindings()).first ?? 0, position: position)
        }.value
        var files: [String: String] = [:]
        for name in ["store.sqlite", "store.sqlite-wal"] {
            let url = store.paths.directory.appending(path: name)
            files[name] = SHA256.hash(data: try Data(contentsOf: url)).map { String($0, radix: 16) }.joined()
        }
        return DiskFullReading(events: read.events, position: read.position, files: files)
    }

    /// The timeline placements of the messages with `bodies`, in order.
    private func placements(of bodies: [String]) async throws -> [Int64] {
        try await launch.owner.readers.read { snapshot throws(StoreFailure) in
            try bodies.map { body throws(StoreFailure) in try snapshot.query(DiskFullPlacements.ofEvent, Self.eventId(of: body)).first ?? 0 }
        }.value
    }

    /// A `/sync` response moving to `next` with bob's `messages` in the room, with the room's state when `joining`.
    private static func response(next: String, messages: [String], joining: Bool) throws -> ServerResponse {
        let state =
            joining
            ? [
                stateEvent("$create", type: "m.room.create", key: "", sender: bob, content: #"{"room_version":"11"}"#),
                stateEvent("$bob-join", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#),
                stateEvent("$me-join", type: "m.room.member", key: me, sender: me, content: #"{"membership":"join"}"#),
            ] : []
        let timeline = messages.enumerated().map { index, body in
            #"{"event_id":"\#(eventId(of: body))","type":"m.room.message","sender":"\#(bob)","origin_server_ts":\#(1_700_000_001_000 + index),"content":{"msgtype":"m.text","body":"\#(body)"}}"#
        }
        let room =
            #""\#(room)":{"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false,"prev_batch":"p-\#(next)"}}"#
        let text = #"{"next_batch":"\#(next)","rooms":{"join":{\#(room)}}}"#
        return .ok(try JSONDocument.parse(Array(text.utf8)).root.decode(JSONValue.self))
    }

    /// A state event at a fixed server time.
    private static func stateEvent(_ id: String, type: String, key: String, sender: String, content: String) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1700000000000,"content":\#(content)}"#
    }

    /// The event ID of the message `body`.
    private static func eventId(of body: String) -> String {
        "$" + body.replacingOccurrences(of: " ", with: "-")
    }
}

/// What the disk-full run saw.
private struct DiskFullRuntimeOutcome {
    /// The account's problem once the first commit failed.
    let healthWhileFull: DeliveryProblem?
    /// The fetches from the stored position at each reading: after the failed commit, 1 ms before and at the first
    /// backoff deadline, 1 ms before and at the second, and after the third backoff with space back.
    let fetchesFromPosition: [Int]
    /// The stored events before the disk filled.
    let eventsBefore: Int64
    /// The store once the failure was reported and after both fetches while full.
    let whileFull: [DiskFullReading]
    /// Each message's timeline placements at the end.
    let placements: [Int64]
    /// The stored position at the end.
    let positionAfter: String?
    /// The account's problem at the end.
    let healthAfter: DeliveryProblem?
}

/// The store as the disk-full run compares it.
private struct DiskFullReading: Equatable {
    /// `event` rows.
    let events: Int64
    /// The stored `next_batch`.
    let position: String?
    /// SHA-256 of `store.sqlite` and of its log.
    let files: [String: String]
}

/// The rows of a reading, read in one snapshot.
private struct DiskFullRows: Sendable {
    /// `event` rows.
    let events: Int64
    /// The stored `next_batch`.
    let position: String?
}

/// Why the rig could not go on.
private enum DiskFullRigFailure: Error {
    /// No ordinal follows the world's last call.
    case noOrdinal
    /// No `/sync` was parked to answer.
    case nothingParked
}

/// The stored events.
private enum DiskFullEventCount: StoreQuery {
    /// Every row of `event`.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM event" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The timeline placements of one event.
private enum DiskFullPlacements: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM timeline_item t JOIN event_ref r ON r.event_nid = t.event_nid WHERE r.event_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
