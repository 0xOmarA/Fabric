import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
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
    @Test
    func bootstrapChunksNeverConsumeToDevice() async throws {
        try await EngineFixture.with { fixture in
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

    /// C82: the bootstrap of six rooms is interrupted at twenty points (four rounds of five: before the job's first
    /// commit, while its chunk request is at the server, and after each of the first three units of its chunk
    /// committed; each a fresh job, cancelled as a killed process stops), then completes; every room's state equals
    /// tuwunel's `GET /state` for its non-member keys, every room has full state coverage, and every plan row is done.
    /// The job runs on a lowered unit budget and spill threshold (`BootstrapBulk`): each room carries about 5 KB of
    /// bulk state, which the snapshot carries in its state and its timeline, more than half a unit's 16 KiB, so the
    /// chunk is applied one room per unit, and the chunk's body is larger than the 8 KiB threshold, so it spills to
    /// `bootstrap.json`, as rooms of hundreds of kilobytes do in production.
    /// Every round after the first starts with a continuity loss whose skeleton plans every room again (DC 6.8), so
    /// every point lands inside a chunk with units left, and the final job resumes what the last round left.
    @Test
    func bootstrapKilledAt20PointsResumesAndEqualsReference() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<BootstrapBulk.rooms {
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
            let tuning = BootstrapTuning(budget: try BootstrapBulk.budget(), spill: try BootstrapBulk.spill())

            // Act
            var interruptions: [Interruption] = []
            for round in 0..<4 {
                if round > 0 {
                    try await owner.write { txn throws(StoreFailure) in _ = try ContinuityLoss(crypto: crypto).apply(.positionRejected, in: &txn) }
                    try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
                }
                for point in BootstrapInterruption.Point.allCases {
                    interruptions.append(try await BootstrapInterruption.run(owner, at: point, fixture: fixture, tuning: tuning))
                }
            }
            let observer = RecordingSyncObserver()
            let report = try await BootstrapJob(
                parts: owner.parts(observer: observer, budget: tuning.budget, bootstrapSpill: tuning.spill), stop: SyncStopSwitch()
            ).drain()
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
            #expect(observer.unitCount >= report.rooms)
            #expect(mismatches.isEmpty)
            #expect(plan.count >= BootstrapBulk.rooms)
            #expect(plan.allSatisfy { $0 == 3 })
            await owner.release()
        }
    }

    /// C82 (ES 4.4; PLAN's `throttled20KBsBootstrapCompletes`): the proxy throttles every `/sync` without `since` on
    /// its virtual clock, and the bootstrap of four rooms (one of them carrying about 6 KB of bulk state) completes
    /// with no request cut by Fabric while bytes flow. The body reaches the coordinator one throttle step at a time,
    /// 20 s of the coordinator's clock apart (`ThrottledBootstrap`), so the chunk flows for far longer than its
    /// computed request's first-byte and idle deadlines together, while no 60 s silence ever passes: the proxy logs
    /// exactly one throttled request per chunk the job applied (a cut chunk asked for again would show as one more),
    /// each finished with status 200 and together carrying the whole bulk state; no chunk failed or restarted, the
    /// chunk was applied in several units of a lowered budget and spilled above a lowered threshold, every plan row is
    /// done and every room is at full state coverage. Alice's `staging/spill/`, removed before the job, exists again
    /// once it ends (the chunk's body went to `bootstrap.json`) and is empty. (The proxy waits out one more step after
    /// a throttled body's last bytes before it ends the answer, so the test moves its clock once more before reading
    /// the finished log.)
    @Test
    func virtualThrottleInitialSyncCompletesWithNoAbortedRequest() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<3 {
                let room = try await fixture.createRoom(name: "Throttle \(index)")
                try await fixture.sendState("m.room.topic", content: ["topic": .string(String(repeating: "t", count: 400))], to: room)
                rooms.append(room)
            }
            let heavy = try await fixture.createRoom(name: "Throttle heavy")
            for key in 0..<BootstrapBulk.eventsPerRoom {
                try await fixture.sendState(BootstrapBulk.type, key: "\(key)", content: BootstrapBulk.content(key), to: heavy)
            }
            rooms.append(heavy)
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            let logStart = try await fixture.net.proxy.logMark()
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .throttle(bytesPerSecond: 2_000))
            let observer = RecordingSyncObserver()
            let traces = ChunkTraceRecorder(fixture.net.coordinator)
            let job = BootstrapJob(
                parts: owner.parts(sender: traces, observer: observer, budget: try BootstrapBulk.budget(), bootstrapSpill: try BootstrapBulk.spill()),
                stop: SyncStopSwitch())
            let startedAt = fixture.net.clocks.continuous.now
            let throttle = ThrottledBootstrap(fixture: fixture, observer: observer, traces: traces, gap: .seconds(20))
            try BootstrapBulk.removeSpillFolder(fixture)

            // Act
            let drained = try await throttle.drain(job)
            let flowed = startedAt.duration(to: fixture.net.clocks.continuous.now)
            let spilledAfter = BootstrapBulk.spillFolderExists(fixture)
            let spillLeftovers = BootstrapBulk.spillFolderContents(fixture)
            try await fixture.net.proxy.advanceClock(by: .seconds(1))
            let throttled = try await fixture.net.proxy.finishedLog(since: logStart) {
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
            let deadlines = TimeoutProfile.computed(attempt: 0)
            #expect(drained.report.rooms >= 4)
            #expect(drained.report.failedChunks == 0)
            #expect(drained.report.restarts == 0)
            #expect(drained.report.chunks > 0)
            #expect(traces.traces.count == drained.report.chunks)
            #expect(throttled.count == drained.report.chunks)
            #expect(throttled.allSatisfy { $0.progress == .finished && $0.status == 200 })
            #expect(throttled.map(\.bytesOut).reduce(0, +) > BootstrapBulk.eventsPerRoom * BootstrapBulk.fill)
            #expect(flowed > deadlines.firstByteDeadline + deadlines.idleDeadline + .seconds(60))
            #expect(drained.steps > 1)
            #expect(observer.unitCount > drained.report.chunks)
            #expect(spilledAfter)
            #expect(spillLeftovers.isEmpty)
            #expect(plan.allSatisfy { $0 == 3 })
            #expect(coverages.allSatisfy { $0?.hasSuffix("|2") == true })
            await owner.release()
        }
    }

    /// R2-PERFORMANCE-02: in an unencrypted room the lazy skeleton named only the latest sender; Carol, who joined
    /// before the skeleton, then speaks, and the incremental response (never lazy, so it repeats no unchanged member
    /// event) names her only as a sender. One `sync.resolveSenders` fetches the member list once, and her display
    /// name renders.
    @Test
    func unencryptedLazySkeletonRoomNamesSendersOnDemand() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let carol = try await fixture.peer("carol")
            _ = try await fixture.net.server.request(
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

/// The bulk state of the bootstrap kill and throttle tests, and the lowered budget and spill threshold its rooms are
/// sized against: each room's bulk state is larger than half a unit's event bytes, so a chunk is applied one room per
/// unit (backbone 2.1), and a chunk of a few such rooms is larger than the spill threshold, so its body spills to
/// `bootstrap.json`, as rooms of hundreds of kilobytes do against the production values.
enum BootstrapBulk {
    /// A custom state type outside the skeleton's summary types, so the skeleton stays small.
    static let type = "org.fabric.test.bulk"
    /// Rooms of the kill test.
    static let rooms = 6
    /// Bulk events per room: six of 800 bytes, which the snapshot carries twice (state and timeline).
    static let eventsPerRoom = 6
    /// Characters of filler in each bulk event.
    static let fill = 800

    /// The content of bulk key `key`.
    static func content(_ key: Int) -> JSONValue {
        ["key": .number(JSONNumber(key)), "fill": .string(String(repeating: "f", count: fill))]
    }

    /// The production budget with a room segment's event bytes lowered to 16 KiB.
    static func budget() throws -> SegmentBudget {
        let standard = SegmentBudget.standard
        return try SegmentBudget(
            toDeviceEvents: standard.toDeviceEvents, rooms: standard.rooms, events: standard.events, bytes: 16 * 1_024, partEvents: standard.partEvents,
            partBytes: standard.partBytes, receiptGroup: standard.receiptGroup)
    }

    /// A bootstrap spill threshold of 8 KiB.
    static func spill() throws -> SpillThreshold {
        try SpillThreshold(bytes: 8 * 1_024)
    }

    /// Removes Alice's `staging/spill/` (process scratch, which the acquisition empties and every reader creates again
    /// when it spills), so that only a later spill makes it exist again.
    static func removeSpillFolder(_ fixture: EngineFixture) throws {
        let folder = fixture.store.paths.spill
        if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Whether Alice's `staging/spill/` exists. The fixture's coordinator keeps every `/sync` body in memory, so once
    /// the folder was removed only a bootstrap chunk that spilled creates it again; deleting its `bootstrap.json`
    /// afterwards leaves the folder.
    static func spillFolderExists(_ fixture: EngineFixture) -> Bool {
        FileManager.default.fileExists(atPath: fixture.store.paths.spill.path(percentEncoded: false))
    }

    /// The names of the files left in Alice's `staging/spill/`; none when the folder does not exist.
    static func spillFolderContents(_ fixture: EngineFixture) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: fixture.store.paths.spill.path(percentEncoded: false))) ?? []
    }
}

/// tuwunel's state of a room, as the bootstrap reference.
enum BootstrapReference {
    /// The non-member state keys of `room` with their event IDs, `type|state_key -> event_id`, sorted.
    static func nonMemberState(of room: RoomId, fixture: EngineFixture) async throws -> [String] {
        let response = try await fixture.net.server.request(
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
