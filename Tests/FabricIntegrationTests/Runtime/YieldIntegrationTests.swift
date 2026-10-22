import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The owner's yield against tuwunel (backbone 3.3; PN 1.3.2; C52): the integration variant of BB-A33, one runtime
/// with the yield requested in-process (the two-process BB-A33 runs in W10.3).
@Suite(.serialized, .scratchDirectory)
struct YieldIntegrationTests {
    /// A black-holed long poll has no byte, so the yield cancels it at once and the next lease starts well inside the
    /// poll's deadline. A room created meanwhile reaches the next owner's first request, whose response is throttled:
    /// a yield while it flows finishes and applies it before the lease ends, so the room is in the store although
    /// every later `/sync`, initial or not, is black-holed.
    ///
    /// "Flows" is the client's view: the yield is asked for only once the coordinator has the throttled response's
    /// head, since the proxy counts bytes handed to its connection, which a loaded client may not have read yet (a yield
    /// then rightly cancels a request that has received no byte). The room is read once the next owner holds the lease:
    /// the yielding owner releases it only after the finished response's final unit committed, so that read is ordered
    /// after the commit that applies the response, and a response lost by the yield fails the test instead of being
    /// waited for.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(3)))
    func yieldCancelsRequestWithoutBytesAndFinishesFlowingResponse() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("yield")
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let first = try await scenario.owner(of: device, in: runtime)
            _ = try await scenario.firstSync(of: device)
            try await scenario.proxy.addRule(RuntimeScenario.longPoll, .blackHole)
            try await eventually("a long poll is black-holed", timeout: .seconds(30)) { try await scenario.proxy.pending().blackHoles >= 1 }
            let clock = ContinuousClock()

            // Act
            let yielded = clock.now
            await runtime.coordinator.yield(device.account.key, reason: .requested)
            let second = try await scenario.nextOwner(of: device, after: first, in: runtime)
            let byteLessYield = clock.now - yielded
            try await eventually("the next owner's long poll is black-holed", timeout: .seconds(30)) {
                try await scenario.proxy.pending().blackHoles >= 2
            }
            let room = try await scenario.createRoom(as: device)
            let mark = try await scenario.proxy.log().count
            try await scenario.proxy.addRule(RuntimeScenario.immediate, .throttle(bytesPerSecond: 2_000), times: 1)
            await runtime.coordinator.yield(device.account.key, reason: .requested)
            let third = try await scenario.nextOwner(of: device, after: second, in: runtime)
            let flowing = try await scenario.flowingResponse(since: mark)
            try await scenario.waitUntilTheClientReceivesItsHead()
            try await scenario.proxy.addRule(RuntimeScenario.anySync, .blackHole)
            await runtime.coordinator.yield(device.account.key, reason: .requested)
            let fourth = try await scenario.nextOwner(of: device, after: third, in: runtime)
            let finished = try await scenario.proxy.finishedLog(since: flowing, timeout: .seconds(30)) { $0.index == flowing }.first
            let roomsKnown = try await RoomProbe.count(of: room, in: fourth.readers)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(byteLessYield < .seconds(10))
            #expect(finished?.progress == .finished)
            #expect(finished?.status == 200)
            #expect(roomsKnown == 1)
        }
    }
}

extension RuntimeScenario {
    /// The proxy match of every `/sync`, initial or not.
    static let anySync = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: syncPath) + "$")

    /// The proxy match of a `/sync` continuation that asks the server not to wait.
    static let immediate = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: syncPath) + "$", since: .present, query: ["timeout": "0"])

    /// The owner that follows `previous` once `previous`'s lease ended and the account was acquired again.
    func nextOwner(of device: RuntimeDevice, after previous: AccountRuntime, in runtime: ProcessRuntime) async throws -> AccountRuntime {
        try await eventuallyFinds("the account is owned again", timeout: .seconds(60)) {
            guard let current = await runtime.coordinator.runtime(of: device.account.key), current.generation != previous.generation else {
                return nil
            }
            return current
        }
    }

    /// Creates a room with a long topic as `device`'s user, directly at the server; returns its ID.
    func createRoom(as device: RuntimeDevice) async throws -> String {
        let created = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: ["name": "flowing", "topic": .string(String(repeating: "flowing response ", count: 300))]),
            bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "createRoom")
        return try created.document().root.decode(String.self, at: "room_id")
    }

    /// Returns once the coordinator reports a response byte (the head or body bytes) for the `/sync` request in flight,
    /// the newest one an engine issued.
    func waitUntilTheClientReceivesItsHead() async throws {
        try await eventually("the client receives the throttled response's head", timeout: .seconds(30)) {
            guard let trace = syncTraces.newest else {
                return false
            }
            return await coordinator.hasResponseBytes(trace: trace)
        }
    }

    /// The log position of the throttled `/sync` logged after `mark`, once its response bytes flow.
    func flowingResponse(since mark: Int) async throws -> Int {
        try await eventuallyFinds("a throttled response flows", timeout: .seconds(30)) {
            try await proxy.log(since: mark).first { entry in
                entry.path == Self.syncPath && entry.faults.contains("throttle") && entry.bytesOut > 0 && entry.progress == .inFlight
            }?.index
        }
    }
}

/// Whether the store knows a room.
private enum RoomProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The number of rows.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// The number of `room_meta` rows of `room` on a fresh snapshot of `readers`.
    static func count(of room: String, in readers: ReaderPool) async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(RoomProbe.ofRoom, room).first ?? 0 }.value
    }
}
