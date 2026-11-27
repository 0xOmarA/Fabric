import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Public rooms Alice reads without joining (owner 2026-11-22, question 5), against tuwunel: Alice's store with DC's
/// projections and the real pagination controller behind the scenario's proxy; Bob owns the rooms.
@Suite(.serialized, .scratchDirectory)
struct PublicHistoryReadingIntegrationTests {
    /// A pass stores Bob's world-readable room as `outsider` with every event in the server's order and no gap, search
    /// covers it to its start, the room list leaves it out, and the members-only room is not stored; Alice sent nothing
    /// but GETs and is in no member list. Bob's next five messages arrive with the next pass and the order stays the
    /// server's. Fails if the room were joined, listed, left with a hole, not refreshed, or the closed room stored.
    @Test func aPassStoresAndPagesAWorldReadableRoomWithoutJoining() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let open = try await Self.bobRoom(name: "Open History", worldReadable: true, fixture)
            let closed = try await Self.bobRoom(name: "Members Only", worldReadable: false, fixture)
            try await fixture.bobSends(300, prefix: "open", in: open)
            try await fixture.bobSends("not for outsiders", in: closed)
            let reading = PublicHistoryReading(parts: Self.parts(fixture, listing: [open, closed]))

            // Act
            let first = try await Self.passToEnd(reading, fixture)
            let membership = try await Self.membership(of: open, fixture)
            let closedMembership = try await Self.membership(of: closed, fixture)
            let order = try await fixture.storedOrder(of: open)
            let serverOrder = try await fixture.serverOrder(of: open)
            let searched = try await fixture.read { snapshot throws(StoreFailure) in
                (try SearchedRooms.of(in: snapshot), try SearchedHistoryReading.of([open], in: snapshot))
            }
            let listed = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ListedRoomsQuery.all, NoBindings()) }
            try await fixture.bobSends(5, prefix: "later", in: open)
            let second = try await Self.passToEnd(reading, fixture)
            let laterOrder = try await fixture.storedOrder(of: open)
            let laterServerOrder = try await fixture.serverOrder(of: open)
            let requests = try await fixture.net.proxy.counters().requests.keys.filter { !$0.hasPrefix("GET ") }
            let members = try await Self.joinedMembers(of: open, fixture)

            // Assert
            #expect(first == .done && second == .done)
            #expect(membership == OwnMembership.outsider.rawValue)
            #expect(closedMembership == nil)
            #expect(order.mainEvents == serverOrder && order.mainGaps.isEmpty)
            #expect(serverOrder.count >= 300)
            #expect(searched.0.contains(open) && !searched.0.contains(closed))
            #expect(searched.1[open] == .all(.roomStart))
            #expect(listed == [0])
            #expect(laterOrder.mainEvents == laterServerOrder && laterOrder.mainGaps.isEmpty)
            #expect(laterOrder.mainEvents.count == order.mainEvents.count + 5)
            #expect(requests.isEmpty, "Alice sent \(requests)")
            #expect(members == [fixture.bob.account.userID.rawValue])
        }
    }

    /// While the history sync of the joined conversations is not complete, a pass reads and stores nothing and says it
    /// waited. Fails if public rooms were read before the conversations the person is in.
    @Test func nothingIsReadBeforeTheJoinedConversationsAreDone() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let open = try await Self.bobRoom(name: "Open Later", worldReadable: true, fixture)
            try await fixture.bobSends(5, prefix: "later", in: open)
            try await fixture.net.proxy.resetCounters()
            let reading = PublicHistoryReading(parts: Self.parts(fixture, listing: [open], joinedDone: false))

            // Act
            let pass = try await Self.passToEnd(reading, fixture)
            let membership = try await Self.membership(of: open, fixture)
            let requests = try await fixture.net.proxy.counters().requests.keys.filter { $0.contains(open.rawValue) }

            // Assert
            #expect(pass == .deferred)
            #expect(membership == nil)
            #expect(requests.isEmpty, "\(requests)")
        }
    }

    /// A room Bob makes public after the reading's first pass, while Alice's joined conversations still wait for their
    /// history (OWNER-5, lead 2026-11-25): a search's ask starts a pass at once, the round it waits for ends with the
    /// room stored as `outsider` and searched, and its message is found. Fails if the ask waited for the joined
    /// conversations or for the next pass (five minutes, an hour), as the reading did before.
    @Test func aRoomMadePublicAfterAPassIsReadForTheSearchThatAsks() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let listing = Shared<[RoomId]>([])
            let board = PublicReadingBoard(running: true)
            let reading = PublicHistoryReading(
                parts: Self.parts(fixture, listing: listing, joinedDone: false), board: board, clock: OpenedClock.continuous(of: fixture.time))
            let loop = PublicHistoryLoop(reading: reading, time: fixture.time)
            let running = fixture.time.activity.root("test.publicHistoryLoop") {
                try? await loop.run(liveness: LivenessReporter(loop: PublicHistoryLoop.name))
            }
            try await Self.settle(fixture, until: { board.passesStarted > 0 })
            let garden = try await Self.bobRoom(name: "Open Garden", worldReadable: true, fixture)
            try await fixture.bobSends("The lanternwick schedule is posted in the open garden.", in: garden)
            listing.withLock { $0 = [garden] }

            // Act
            let round = try #require(board.ask())
            let waited = Shared<PublicReadingWait?>(nil)
            let waiter = fixture.time.activity.root("test.search") {
                let answer = await board.waitForRound(round, within: .seconds(60), time: fixture.time)
                waited.withLock { $0 = answer }
            }
            try await Self.settle(fixture, until: { waited.withLock { $0 } != nil })
            await waiter.value
            let membership = try await Self.membership(of: garden, fixture)
            let searched = try await fixture.read { snapshot throws(StoreFailure) in try SearchedRooms.of(in: snapshot) }
            let stored = try await fixture.storedOrder(of: garden)
            running.cancel()

            // Assert
            #expect(waited.withLock { $0 } == .read)
            #expect(membership == OwnMembership.outsider.rawValue)
            #expect(searched.contains(garden))
            #expect(!stored.mainEvents.isEmpty)
        }
    }

    /// Moves the clocks 250 ms at a time, each once the activity is idle, until `done` holds; at most 60 s.
    static func settle(_ fixture: HistoryFixture, until done: @Sendable () -> Bool) async throws {
        for _ in 0..<240 {
            _ = await fixture.time.activity.idle()
            if done() {
                return
            }
            await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
        }
        throw PublicHistoryTestFailure.neverFinished
    }

    /// The reading's parts over the fixture, listing what `listing` holds when the pass lists.
    static func parts(_ fixture: HistoryFixture, listing: Shared<[RoomId]>, joinedDone: Bool) -> PublicHistoryParts {
        parts(fixture, list: { listing.withLock { $0 } }, joinedDone: joinedDone)
    }

    /// A room Bob creates in the public directory, readable by anyone when `worldReadable`.
    static func bobRoom(name: String, worldReadable: Bool, _ fixture: HistoryFixture) async throws -> RoomId {
        let visibility: JSONValue = worldReadable ? "world_readable" : "shared"
        let body: JSONValue = [
            "name": .string(name), "visibility": "public", "preset": "public_chat",
            "initial_state": [["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": visibility]]],
        ]
        let response = try await fixture.net.server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: fixture.bob.account
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }

    /// The reading's parts over the fixture, listing exactly `listing` (the shared server's directory holds other tests'
    /// rooms; the directory's own filter is `PublicHistoryIntegrationTests`').
    static func parts(_ fixture: HistoryFixture, listing: [RoomId], joinedDone: Bool = true) -> PublicHistoryParts {
        parts(fixture, list: { listing }, joinedDone: joinedDone)
    }

    /// The reading's parts over the fixture, listing what `list` gives when the pass lists.
    static func parts(_ fixture: HistoryFixture, list listed: @escaping @Sendable () -> [RoomId], joinedDone: Bool) -> PublicHistoryParts {
        let controller = fixture.controller
        let coordinator = fixture.net.coordinator
        let scope = fixture.net.scope
        let writer = fixture.writer
        let time = fixture.time
        let alice = fixture.net.alice
        return PublicHistoryParts(
            readers: fixture.readers,
            write: { origin, body throws(StoreFailure) in
                let now = time.continuousNow
                return try await writer.write(origin, context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
            },
            list: { () async throws(NetworkFailure) in listed() },
            directory: DirectoryReader(device: OwnDevice(user: alice.userID, device: alice.deviceID, account: fixture.net.account), sender: coordinator),
            account: alice.userID, paging: { await controller.paginate($0) }, quiet: { await coordinator.untilForegroundQuiet(scope) },
            joinedDone: { joinedDone })
    }

    /// Runs one pass as a tracked root, moving the clocks 250 ms at a time until it returns.
    static func passToEnd(_ reading: PublicHistoryReading, _ fixture: HistoryFixture) async throws -> PublicHistoryPass {
        let done = Shared<PublicHistoryPass?>(nil)
        let run = fixture.time.activity.root("test.publicHistory") {
            let pass = await reading.pass()
            done.withLock { $0 = pass }
        }
        for _ in 0..<2_000 {
            _ = await fixture.time.activity.idle()
            if let pass = done.withLock({ $0 }) {
                await run.value
                return pass
            }
            await fixture.net.advance(by: .milliseconds(250), step: .milliseconds(250))
        }
        run.cancel()
        throw PublicHistoryTestFailure.neverFinished
    }

    /// `room_meta.own_membership` of `room`, nil when the store does not know it.
    static func membership(of room: RoomId, _ fixture: HistoryFixture) async throws -> Int64? {
        try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(OwnMembershipCodeQuery.ofRoom, Parameters(room.rawValue)).first }
    }

    /// The joined members of `room` as Bob reads them.
    static func joinedMembers(of room: RoomId, _ fixture: HistoryFixture) async throws -> [String] {
        let response = try await fixture.net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/joined_members", body: nil), as: fixture.bob.account
        ).requiring(status: 200..<300, path: "joined_members")
        return try response.document().root.member("joined").members().map(\.key.rawValue).sorted()
    }
}

/// Why a pass test could not finish.
enum PublicHistoryTestFailure: Error {
    /// The pass never returned within the clock steps.
    case neverFinished
}

/// A room's own membership code by its ID.
enum OwnMembershipCodeQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = Parameters<String>
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// How many rooms the room list holds.
enum ListedRoomsQuery: StoreQuery {
    /// Every one.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM room_list_entry" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
