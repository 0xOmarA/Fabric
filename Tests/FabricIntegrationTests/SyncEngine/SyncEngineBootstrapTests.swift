import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The bootstrap of a new stream and the on-demand resolution of senders (DC 6.5, 9.3; C19, C82; attack
/// R2-PERFORMANCE-02). The oracle is tuwunel: its own `GET /state` for every bootstrapped room, and the proxy's counts
/// of requests with and without `since`.
@Suite(.scratchDirectory)
struct SyncEngineBootstrapTests {
    /// C19: bootstrap chunks carry no `since`, so they acknowledge nothing: Bob's room key, queued for Alice's device
    /// while the chunks run, is ignored by them and reaches the store through the stream, which then decrypts Bob's
    /// message; no request with `since` is issued while the chunks run.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func bootstrapChunksNeverConsumeToDevice() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-todevice") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            for index in 0..<3 {
                let other = try await fixture.createRoom(name: "Other \(index)")
                try await fixture.send("history \(index)", to: other)
            }
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let event = try await bob.sendText("after the skeleton", to: room)
            let continuationsBefore = try await fixture.continuations()

            // Act
            let report = try await BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch()).drain()
            let continuationsAfter = try await fixture.continuations()
            let decryptedByChunks = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) != nil }
            let decrypted = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }
            await bob.stop()

            // Assert
            #expect(report.rooms >= 4)
            #expect(continuationsAfter == continuationsBefore)
            #expect(decryptedByChunks == nil)
            #expect(plan.count == report.rooms)
            #expect(plan.allSatisfy { $0 == 3 })
            #expect(decrypted == "after the skeleton")
            await owner.release()
        }
    }

    /// C82: the bootstrap of twelve rooms is interrupted at twenty points (four rounds of five: before the job's first
    /// commit, while its chunk request is at the server, and after each of the first three units of its chunk
    /// committed; each a fresh job, cancelled as a killed process stops), then completes; every room's state equals
    /// tuwunel's `GET /state` for its non-member keys, every room has full state coverage, and every plan row is done.
    /// Each room carries 600 KB of state, so the chunk is applied one room per unit and spills to `bootstrap.json`;
    /// every round after the first starts with a continuity loss whose skeleton plans every room again (DC 6.8), so
    /// every point lands inside a chunk with units left, and the final job resumes what the last round left.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func bootstrapKilledAt20PointsResumesAndEqualsReference() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-kill") { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<12 {
                let room = try await fixture.createRoom(name: "Kill \(index)")
                try await fixture.sendState("m.room.topic", content: ["topic": .string("topic \(index)")], to: room)
                for key in 0..<BootstrapBulk.eventsPerRoom {
                    try await fixture.sendState(BootstrapBulk.type, key: "\(key)", content: BootstrapBulk.content(key), to: room)
                }
                try await fixture.send("message \(index)", to: room)
                rooms.append(room)
            }
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let crypto = owner.crypto

            // Act
            var interruptions: [Interruption] = []
            for round in 0..<4 {
                if round > 0 {
                    try await owner.write { txn throws(StoreFailure) in _ = try ContinuityLoss(crypto: crypto).apply(.positionRejected, in: &txn) }
                    try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
                }
                for point in BootstrapInterruption.Point.allCases {
                    interruptions.append(try await BootstrapInterruption.run(owner, at: point, fixture: fixture))
                }
            }
            let report = try await BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch()).drain()
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            var mismatches: [String] = []
            for room in rooms {
                let stored = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(NonMemberStateProbe.ofRoom, room.rawValue) }
                let server = try await BootstrapReference.nonMemberState(of: room, fixture: fixture)
                let coverage = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.coverage(of: room, snapshot) }
                if stored != server || coverage?.hasSuffix("|2") != true {
                    mismatches.append(room.rawValue)
                }
            }

            // Assert
            #expect(interruptions == Array(repeating: BootstrapInterruption.Point.allCases.map(\.expected), count: 4).flatMap { $0 })
            #expect(report.rooms > 0)
            #expect(report.failedChunks == 0)
            #expect(mismatches.isEmpty)
            #expect(plan.count >= 12)
            #expect(plan.allSatisfy { $0 == 3 })
            await owner.release()
        }
    }

    /// C82 (ES 4.4 `throttledInitialSyncCompletesWithNoAbortedRequest`; PLAN's `throttled20KBsBootstrapCompletes`): with
    /// the proxy throttling every `/sync` without `since` to 20 KB/s, a bootstrap whose chunks carry about 5 MB (one room
    /// with 70 state events of 58 KB, about four minutes at that rate, beside six rooms with a 4,000-character topic)
    /// completes with no request cut by Fabric while bytes flow: the proxy logs exactly one throttled request per chunk
    /// the job applied (a cut chunk asked for again would show as one more), each finished with status 200, together
    /// carrying the whole heavy state; no chunk failed or restarted, every plan row is done and every room is at full
    /// state coverage.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(12)))
    func throttledInitialSyncCompletesWithNoAbortedRequest() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-throttle") { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<6 {
                let room = try await fixture.createRoom(name: "Throttle \(index)")
                try await fixture.sendState("m.room.topic", content: ["topic": .string(String(repeating: "t", count: 4_000))], to: room)
                rooms.append(room)
            }
            let heavy = try await fixture.createRoom(name: "Throttle heavy")
            for key in 0..<ThrottledBulk.events {
                try await fixture.sendState(BootstrapBulk.type, key: "\(key)", content: ThrottledBulk.content(key), to: heavy)
            }
            rooms.append(heavy)
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let logStart = (try await fixture.net.proxy.log().last?.index ?? -1) + 1
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .throttle(bytesPerSecond: 20_000))

            // Act
            let report = try await BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch()).drain()
            let throttled = try await fixture.net.proxy.log(since: logStart).filter {
                $0.path == "/_matrix/client/v3/sync" && $0.faults.contains("throttle")
            }
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            let bootstrapped = rooms
            let coverages = try await owner.read { snapshot throws(StoreFailure) in
                var coverages: [String?] = []
                for room in bootstrapped {
                    coverages.append(try EngineProbes.coverage(of: room, snapshot))
                }
                return coverages
            }

            // Assert
            #expect(report.rooms >= 7)
            #expect(report.failedChunks == 0)
            #expect(report.restarts == 0)
            #expect(report.chunks > 0)
            #expect(throttled.count == report.chunks)
            #expect(throttled.allSatisfy { $0.progress == .finished && $0.status == 200 })
            #expect(throttled.map(\.bytesOut).reduce(0, +) > ThrottledBulk.events * ThrottledBulk.fill)
            #expect(plan.allSatisfy { $0 == 3 })
            #expect(coverages.allSatisfy { $0?.hasSuffix("|2") == true })
            await owner.release()
        }
    }

    /// R2-PERFORMANCE-02: in an unencrypted room the lazy skeleton named only the latest sender; Carol, who joined
    /// before the skeleton, then speaks, and the incremental response (never lazy, so it repeats no unchanged member
    /// event) names her only as a sender. One `sync.resolveSenders` fetches the member list once, and her display
    /// name renders.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func unencryptedLazySkeletonRoomNamesSendersOnDemand() async throws {
        try await EngineFixture.with(suite: "w61-senders") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let carol = try await fixture.peer("carol")
            _ = try await fixture.net.instance.request(
                RawAdminRequest(
                    method: .put, path: "/_matrix/client/v3/profile/\(carol.account.userID.rawValue)/displayname", body: ["displayname": "Carol Example"]),
                as: carol.account
            ).requiring(status: 200..<300, path: "displayname")
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            try await bob.invite(carol.account.userID, to: room)
            try await carol.join(room)
            try await bob.sendText("latest before the skeleton", to: room)
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let event = try await carol.sendText("carol speaks", to: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
            let unnamed = try await owner.read { snapshot throws(StoreFailure) in
                try RoomSummaryRead.memberName(of: carol.account.userID, in: room, snapshot: snapshot)
            }
            let membersRequestsBefore = try await fixture.membersRequests(in: room)

            // Act
            try await owner.settleIntents(prefix: "sync.resolveSenders")
            let name = try await owner.read { snapshot throws(StoreFailure) in try RoomSummaryRead.memberName(of: carol.account.userID, in: room, snapshot: snapshot) }
            let coverage = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.coverage(of: room, snapshot) }
            let membersRequests = try await fixture.membersRequests(in: room)
            await bob.stop()
            await carol.stop()

            // Assert
            #expect(unnamed == .notNamed)
            #expect(name == .named(UserText("Carol Example")))
            #expect(coverage?.hasPrefix("2|") == true)
            #expect(membersRequests - membersRequestsBefore == 1)
            await owner.release()
        }
    }
}

/// The bulk state that makes each room of the kill test larger than half a unit's 2 MiB budget, so its chunk is
/// applied one room per unit (backbone 2.1) and its body spills to `bootstrap.json`.
enum BootstrapBulk {
    /// A custom state type outside the skeleton's summary types, so the skeleton stays small.
    static let type = "org.fabric.test.bulk"
    /// Bulk events per room: ten of 60 KB, which the snapshot carries twice (state and timeline).
    static let eventsPerRoom = 10

    /// The content of bulk key `key`.
    static func content(_ key: Int) -> JSONValue {
        ["key": .number(JSONNumber(key)), "fill": .string(String(repeating: "f", count: 60_000))]
    }
}

/// The heavy room of the throttled bootstrap: about 4 MB of state, plus the newest 20 of its events again in the
/// snapshot's timeline, so its chunk carries about 5 MB and takes about four minutes at 20 KB/s (ES 4.4, C82).
enum ThrottledBulk {
    /// State events in the room.
    static let events = 70
    /// Characters of filler in each.
    static let fill = 58_000

    /// The content of key `key`.
    static func content(_ key: Int) -> JSONValue {
        ["key": .number(JSONNumber(key)), "fill": .string(String(repeating: "f", count: fill))]
    }
}

/// tuwunel's state of a room, as the bootstrap reference.
enum BootstrapReference {
    /// The non-member state keys of `room` with their event IDs, `type|state_key -> event_id`, sorted.
    static func nonMemberState(of room: RoomId, fixture: EngineFixture) async throws -> [String] {
        let response = try await fixture.net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state"), as: fixture.net.alice
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root.elements().compactMap { event -> String? in
            let type = try event.decode(String.self, at: "type")
            guard type != "m.room.member" else {
                return nil
            }
            return "\(type)|\(try event.decode(String.self, at: "state_key")) -> \(try event.decode(String.self, at: "event_id"))"
        }.sorted()
    }
}

/// The proxy's count of `/members` requests of a room.
extension EngineFixture {
    /// The requests Fabric sent to `GET /rooms/{room}/members`.
    func membersRequests(in room: RoomId) async throws -> Int {
        try await net.proxy.counters().requests.filter { ($0.key.removingPercentEncoding ?? $0.key).contains("/rooms/\(room.rawValue)/members") }.values
            .reduce(0, +)
    }
}

/// A room's non-member state keys, `type|state_key -> event_id`, sorted.
enum NonMemberStateProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.type || '|' || s.state_key || ' -> ' || er.event_id FROM room_state AS s
        JOIN room_ref AS r ON r.room_nid = s.room_nid JOIN event_ref AS er ON er.event_nid = s.event_nid
        WHERE r.room_id = ?1 AND s.type <> 'm.room.member' ORDER BY 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
