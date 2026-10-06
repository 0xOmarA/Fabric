import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The bootstrap of a new stream and the on-demand resolution of senders (DC 6.5, 9.3; C19, C82; attack
/// R2-PERFORMANCE-02). The oracle is tuwunel: its own `GET /state` for every bootstrapped room, and the proxy's counts
/// of requests with and without `since`.
@Suite(.scratchDirectory)
struct SyncEngineBootstrapTests {
    /// C19: bootstrap chunks carry no `since`, so they acknowledge nothing: Bob's room key, queued for Alice's device
    /// while the chunks run, is ignored by them and reaches the store through the stream, which then decrypts Bob's
    /// message; no request with `since` is issued while the chunks run.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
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
    /// commit, while its chunk request is at the server, and after each of its first three commits; each a fresh job,
    /// cancelled as a killed process stops), then completes; every room's state equals tuwunel's `GET /state` for its
    /// non-member keys, every room has full state coverage, and every plan row is done.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func bootstrapKilledAt20PointsResumesAndEqualsReference() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-kill") { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<12 {
                let room = try await fixture.createRoom(name: "Kill \(index)")
                try await fixture.sendState("m.room.topic", content: ["topic": .string("topic \(index)")], to: room)
                try await fixture.send("message \(index)", to: room)
                rooms.append(room)
            }
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }

            // Act
            for point in 0..<20 {
                try await BootstrapInterruption.run(owner, at: BootstrapInterruption.Point.allCases[point % 5], fixture: fixture)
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
            #expect(mismatches.isEmpty)
            #expect(plan.count >= 12)
            #expect(plan.allSatisfy { $0 == 3 })
            #expect(report.failedChunks == 0)
            await owner.release()
        }
    }

    /// C82: with the proxy throttling the bootstrap's responses to 20 KB/s, the bootstrap still completes: every plan
    /// row done and every room at full state coverage.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func throttled20KBsBootstrapCompletes() async throws {
        try await EngineFixture.with(suite: "w61-bootstrap-throttle") { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<6 {
                let room = try await fixture.createRoom(name: "Throttle \(index)")
                try await fixture.sendState("m.room.topic", content: ["topic": .string(String(repeating: "t", count: 4_000))], to: room)
                rooms.append(room)
            }
            let owner = try await fixture.acquire()
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.streaming(snapshot) }
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .throttle(bytesPerSecond: 20_000))

            // Act
            let report = try await BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch()).drain()
            let plan = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.planStates(snapshot) }
            let throttled = rooms
            let coverages = try await owner.read { snapshot throws(StoreFailure) in
                var coverages: [String?] = []
                for room in throttled {
                    coverages.append(try EngineProbes.coverage(of: room, snapshot))
                }
                return coverages
            }

            // Assert
            #expect(report.rooms >= 6)
            #expect(plan.allSatisfy { $0 == 3 })
            #expect(coverages.allSatisfy { $0?.hasSuffix("|2") == true })
            await owner.release()
        }
    }

    /// R2-PERFORMANCE-02: in an unencrypted room the lazy skeleton named only the latest sender; Carol, who joined
    /// before the skeleton, then speaks, and the incremental response (never lazy, so it repeats no unchanged member
    /// event) names her only as a sender. One `sync.resolveSenders` fetches the member list once, and her display
    /// name renders.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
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

/// Interrupting a bootstrap job at a chosen point, as a kill would.
enum BootstrapInterruption {
    /// Where the job is interrupted.
    enum Point: CaseIterable {
        /// Before its first commit.
        case beforeAnyCommit
        /// While a chunk request is at the server.
        case requestInFlight
        /// After its first commit.
        case afterFirstCommit
        /// After its second commit.
        case afterSecondCommit
        /// After its third commit.
        case afterThirdCommit
    }

    /// Runs a fresh job and cancels it at `point` (or lets it finish when it ends first).
    static func run(_ owner: EngineOwner, at point: Point, fixture: EngineFixture) async throws {
        let subscription = owner.feed.subscribeToEveryCommit()
        let requestsBefore = try await fixture.initialRequests()
        let job = BootstrapJob(parts: owner.parts(), stop: SyncStopSwitch())
        let finished = JobCommits()
        let task = Task {
            let report = try await job.drain()
            finished.markFinished()
            return report
        }
        let commits = JobCommits()
        switch point {
        case .beforeAnyCommit:
            break
        case .requestInFlight:
            try? await eventually("the chunk request reaches the server", timeout: .seconds(10)) {
                try await fixture.initialRequests() > requestsBefore || finished.isFinished
            }
        case .afterFirstCommit, .afterSecondCommit, .afterThirdCommit:
            let wanted = point == .afterFirstCommit ? 1 : point == .afterSecondCommit ? 2 : 3
            try? await eventually("the job commits \(wanted) times", timeout: .seconds(10)) {
                commits.count(subscription.drain()) >= wanted || finished.isFinished
            }
        }
        task.cancel()
        _ = await task.result
    }
}

/// Counts the bootstrap job's commits among drained records, and whether the job's drain returned.
final class JobCommits: Sendable {
    /// The count so far.
    private let total = Mutex(0)
    /// Whether the drain returned.
    private let done = Mutex(false)

    /// Records that the drain returned.
    func markFinished() {
        done.withLock { $0 = true }
    }

    /// Whether the drain returned.
    var isFinished: Bool {
        done.withLock { $0 }
    }

    /// An empty count.
    init() {}

    /// Adds the job's commits among `records`; returns the total.
    func count(_ records: [CommitRecord]) -> Int {
        let added = records.count { record in
            guard case .job(let name, _) = record.origin else {
                return false
            }
            return name.rawValue == "bootstrap"
        }
        return total.withLock { total in
            total += added
            return total
        }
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
        try await net.proxy.counters().requests.filter { ($0.key.removingPercentEncoding ?? $0.key).contains("/members") }.values.reduce(0, +)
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
