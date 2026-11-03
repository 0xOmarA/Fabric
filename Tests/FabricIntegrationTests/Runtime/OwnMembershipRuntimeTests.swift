import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The targeted read of the user's own member event (`sync.verifyOwnMembership`, DC 9.1, 6.10; C49) through the
/// production runtime (`ProcessRuntime` over tuwunel), behind a server that lazy-loads members everywhere (the
/// `lazy-everywhere` proxy profile of PLAN W13.1's sweep, which found the read missing).
@Suite(.serialized, .scratchDirectory)
struct OwnMembershipRuntimeTests {
    /// The user is invited; while the runtime's long poll is held at the proxy, the user joins on another client and
    /// Bob sends 25 messages, so the join reaches the runtime in a limited batch whose 20 events are all Bob's and
    /// whose state holds no member event of the user. The runtime reads the user's member event back once and the
    /// room becomes joined; without the read it would stay an invite.
    @Test(.engineGate(.shared))
    func joinMadeElsewhereBehindALazyServerIsReadBackAndJoined() async throws {
        try await RuntimeScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let device = try await scenario.signIn("lazyjoin")
            let bob = try await scenario.server.registerUser(prefix: "bob")
            try await scenario.proxy.setProfiles([.lazyEverywhere])
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            let room = try await scenario.lazyRoom(by: bob, inviting: device)
            try await Self.waitForOwnMembership(.invited, of: room, in: owner)
            try await scenario.proxy.awaitParked(.exactly(1))
            let polling = try await scenario.proxy.log().filter { $0.path == RuntimeScenario.syncPath && $0.progress == .inFlight }.map(\.index)
            let gate = try await scenario.proxy.addRule(RuntimeScenario.continuation, .delay(Self.hold, at: .request))
            try await scenario.putAccountData("app.fabric.test.flush", ["at": .string(UUID().uuidString)], as: device)
            _ = try await scenario.proxy.finishedLog { polling.contains($0.index) }
            try await scenario.proxy.awaitParked(.exactly(1))
            try await scenario.join(room, as: device)
            for index in 0..<25 {
                try await scenario.send("lazy \(index)", in: room, as: bob)
            }
            let mark = try await scenario.proxy.logMark()

            // Act
            try await scenario.proxy.removeRule(gate)
            try await scenario.proxy.advanceClock(by: Self.hold)
            try await Self.waitForOwnMembership(.joined, of: room, in: owner)
            let reads = try await scenario.proxy.log(since: mark).filter { $0.method == "GET" && $0.path.contains("/state/m.room.member/") }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(reads.count == 1, "own member reads: \(reads.map(\.path))")
            #expect(reads.allSatisfy { $0.status == 200 })
        }
    }

    /// How long the gate holds a continuation, on the proxy's virtual clock.
    private static let hold = Duration.seconds(3_600)

    /// Waits until `owner`'s store holds `membership` as the user's own membership in `room`: read now and after each
    /// of its commits, with no deadline (a wait that never ends is the runner watchdog's, which names it).
    private static func waitForOwnMembership(_ membership: OwnMembership, of room: RoomId, in owner: AccountRuntime) async throws {
        let readers = owner.readers
        let found = await PendingWaits.shared.awaiting("the room's own membership is \(membership)") { () async -> Bool? in
            await CommitWait.until(feed: owner.feed) { () async -> Bool? in
                let code = try? await readers.read { snapshot throws(StoreFailure) in try snapshot.query(OwnMembershipProbe.ofRoom, room.rawValue) }
                    .value.first
                return code == membership.rawValue ? true : nil
            }
        }
        guard found != nil else {
            throw OwnMembershipWaitEnded.beforeMembership(membership)
        }
    }
}

extension RuntimeScenario {
    /// Creates an unencrypted room as `creator` that invites `device`'s user, directly at the server; returns its ID.
    func lazyRoom(by creator: TestAccount, inviting device: RuntimeDevice) async throws -> RoomId {
        let created = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: ["name": "lazy", "preset": "private_chat", "invite": [.string(device.user.userID.rawValue)]]),
            bearer: creator.accessToken
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try created.document().root.decode(String.self, at: "room_id"))
    }

    /// Joins `room` as `device`'s user, directly at the server, as another client of the user does.
    func join(_ room: RoomId, as device: RuntimeDevice) async throws {
        _ = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(Self.encoded(room))/join", body: [:]), bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "join")
    }

    /// Sends a text message of `body` into `room` as `sender`, directly at the server.
    func send(_ body: String, in room: RoomId, as sender: TestAccount) async throws {
        _ = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(Self.encoded(room))/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(body)]),
            bearer: sender.accessToken
        ).requiring(status: 200..<300, path: "send")
    }

    /// `room` as a path segment.
    private static func encoded(_ room: RoomId) -> String {
        room.rawValue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "!:"))) ?? room.rawValue
    }
}

/// Why a wait for the user's own membership ended without it.
private enum OwnMembershipWaitEnded: Error {
    /// The account's commit feed ended (or the wait was cancelled) before the store held this membership.
    case beforeMembership(OwnMembership)
}

/// The user's own membership code of a room.
private enum OwnMembershipProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
