import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a response may never do to the store (backbone 2.6, 2.7, 8.2; BB-A5, BB-A13; C46, C47).
@Suite(.scratchDirectory)
struct SyncEngineIntegrityTests {
    /// The most held continuations the key test lets go before it gives up on the key: nio sends the key in the
    /// response after its message at the latest, and a long poll may take a second release to end.
    static let continuationLimit = 8

    /// BB-A5: Bob's room key reaches Alice's device over Olm; the proxy holds every `/sync` continuation at its
    /// arrival, and when it holds the one that follows the response carrying the key, the store already holds the
    /// decrypted message and the session: the request that acknowledges the to-device event starts only after the
    /// commit that wrote its effects. The test lets one held continuation go at a time, on the proxy's virtual clock,
    /// and reads the store each time the next one is held and nothing else is open, so a key that nio's to-device send
    /// brings one response later costs one more release, not a wait on the machine's clock. The writer connection
    /// reports `fullfsync` (store probe: weaker oracle for "the commit is power-safe").
    @Test(.engineGate(.shared))
    func toDeviceAcknowledgedOnlyAfterPowerSafeCommit() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            let event = try await bob.sendText("acknowledged after commit", to: room)
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .delay(.seconds(3_600), at: .request))
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(), stop: stop)
            try await fixture.net.proxy.awaitPending(.waiting, .exactly(1))
            let heldFirst = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }

            // Act
            var body: String?
            var releases = 0
            while body == nil, releases < Self.continuationLimit {
                try await fixture.net.proxy.advanceClock(by: .seconds(3_600))
                releases += 1
                try await fixture.net.proxy.awaitParked(.exactly(1))
                body = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }
            }
            let durability = try await owner.writer.durabilityReport()
            stop.request(.terminating)
            _ = try await task.value
            await bob.stop()

            // Assert
            #expect(heldFirst == nil)
            #expect(body == "acknowledged after commit")
            #expect(durability.fullfsync == .enabled)
            #expect(durability.synchronous == .full)
            await owner.release()
        }
    }

    /// BB-A13: one response carries a 300-byte user ID, an event without `type`, a lone surrogate, power levels with
    /// `users: "nope"` and an unknown join rule: every other event commits, the room's summary exists, and the position
    /// advances to the response's `next_batch` (a token tuwunel issued, so the stream continues). The proxy holds the
    /// continuation from that token, so no later answer moves the position on before the test reads it.
    @Test(.engineGate(.shared), .timeLimit(.minutes(3)))
    func poisonItemsDoNotBlockBatchOrRoom() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Poison")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let since = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            try await fixture.send("moves the server's stream", to: room)
            let next = try await fixture.nextToken(after: since)
            let body = PoisonBody.text(room: room, alice: fixture.alice, nextBatch: next)
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", query: ["since": next.rawValue]), .hold(name: "after the poison", until: .release))
            try await fixture.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .replace(ReplacementResponse(status: 200, body: .text(body)), forward: .never), times: 1)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) == next }
            let ids = try ["$good1", "$surrogate", "$good2", "$long", "$notype"].map(PoisonBody.event)
            let placed = try await owner.read { snapshot throws(StoreFailure) in
                var placed: [Bool] = []
                for id in ids {
                    placed.append(try EngineProbes.placed(id, in: room, snapshot))
                }
                return placed
            }
            let summary = try await owner.read { snapshot throws(StoreFailure) in try RoomSummaryRead.summary(of: room, in: snapshot) }
            let stateRows = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StateValidityProbe.ofRoom, room.rawValue) }
            let position = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) }

            // Assert
            #expect(placed == [true, true, true, false, false])
            #expect(summary != .notSummarised)
            #expect(stateRows.contains("m.room.power_levels|2"))
            #expect(stateRows.contains("m.room.join_rules|1"))
            #expect(position == next)
            #expect(next != since)
            await owner.release()
        }
    }

    /// C46: the stream stays correct under the proxy's spec-minimum profile (every omissible field stripped,
    /// `use_state_after` dropped from requests, so state arrives as legacy `state` plus timeline) and its
    /// lazy-everywhere profile (member events of non-senders stripped): the store's order equals tuwunel's and a
    /// state change made in the timeline reaches the state map.
    @Test(.engineGate(.shared), .timeLimit(.minutes(4)), arguments: [ProxyProfile.specMinimum, .lazyEverywhere])
    func profileRunsKeepStreamCorrect(_ profile: ProxyProfile) async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            try await fixture.net.proxy.setProfiles([profile])
            let room = try await fixture.createRoom(name: "Profiles")
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            var sent: [EventId] = []
            for index in 0..<3 {
                sent.append(try await fixture.send("profile \(index)", to: room))
            }
            let rename = try await fixture.sendState("m.room.name", content: ["name": "Renamed"], to: room)
            sent.append(rename)
            sent.append(try await fixture.send("after rename", to: room))
            let last = try #require(sent.last)

            // Act
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
            let stored = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) }
            let name = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StateEventProbe.ofKey, Parameters(room.rawValue, "m.room.name")) }
            let server = try await fixture.serverOrder(of: room)

            // Assert
            #expect(Array(StoredOrder(rows: stored).mainEvents.suffix(5)) == sent.map(\.rawValue))
            #expect(Array(server.suffix(5)) == sent.map(\.rawValue))
            #expect(name == [rename.rawValue])
            await owner.release()
        }
    }
}

/// The crafted response of the poison test.
enum PoisonBody {
    /// The event ID of a short name.
    static func event(_ name: String) throws -> EventId {
        try EventId(name + ":fabric.test")
    }

    /// The body text: valid events around poison items, and poison state.
    static func text(room: RoomId, alice: UserId, nextBatch: SyncToken) -> String {
        let longUser = "@" + String(repeating: "a", count: 300) + ":fabric.test"
        let me = alice.rawValue
        let timeline = [
            #"{"event_id":"$good1:fabric.test","type":"m.room.message","sender":"\#(me)","origin_server_ts":1,"content":{"msgtype":"m.text","body":"before"}}"#,
            #"{"event_id":"$long:fabric.test","type":"m.room.message","sender":"\#(longUser)","origin_server_ts":2,"content":{"msgtype":"m.text","body":"long"}}"#,
            #"{"event_id":"$notype:fabric.test","sender":"\#(me)","origin_server_ts":3,"content":{}}"#,
            #"{"event_id":"$surrogate:fabric.test","type":"m.room.message","sender":"\#(me)","origin_server_ts":4,"content":{"msgtype":"m.text","body":"\ud800 lone"}}"#,
            #"{"event_id":"$good2:fabric.test","type":"m.room.message","sender":"\#(me)","origin_server_ts":5,"content":{"msgtype":"m.text","body":"after"}}"#,
        ]
        let state = [
            #"{"event_id":"$pl:fabric.test","type":"m.room.power_levels","state_key":"","sender":"\#(me)","origin_server_ts":6,"content":{"users":"nope"}}"#,
            #"{"event_id":"$jr:fabric.test","type":"m.room.join_rules","state_key":"","sender":"\#(me)","origin_server_ts":7,"content":{"join_rule":"org.example.unknown"}}"#,
        ]
        return #"{"next_batch":"\#(nextBatch.rawValue)","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false},"state_after":{"events":[\#(state.joined(separator: ","))]}}}}}"#
    }
}

/// A room's state keys with their validity code, `type|validity`.
enum StateValidityProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// `type|validity`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT s.type || '|' || s.validity FROM room_state AS s JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE r.room_id = ?1 AND s.state_key = ''"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The event ID in effect for a room's state key `""` of one type.
enum StateEventProbe: StoreQuery {
    /// By room ID and type.
    case ofKey

    /// The room ID and the type.
    typealias Bindings = Parameters<String, String>
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id FROM room_state AS s JOIN room_ref AS r ON r.room_nid = s.room_nid JOIN event_ref AS er ON er.event_nid = s.event_nid
        WHERE r.room_id = ?1 AND s.type = ?2 AND s.state_key = ''
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
