import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A suspended account's parked work through the production runtime (`ProcessRuntime` over tuwunel behind the fault
/// proxy; client-server API "Account suspension"; EI 1.11; CR-W0-17): the owner's restriction release probes the
/// oldest parked send once per maintenance interval and releases every other one only after a probe goes through.
/// The proxy answers the account's message sends with the spec's `403 M_USER_SUSPENDED` while the suspension lasts,
/// because tuwunel cannot suspend an account through its client API; everything else is the server's own answer. The
/// runtime runs on virtual clocks, so an interval is an advance of the test's clock.
@Suite(.serialized, .scratchDirectory)
struct AccountRestrictionRuntimeTests {
    /// Two sends into two rooms are refused and park. While the suspension lasts, each advance of one maintenance
    /// interval makes exactly one probe request, always the older send's, with its original transaction ID; the younger
    /// send is never probed. After the suspension lifts, the next interval's probe goes through and the younger send is
    /// released with it: both reach tuwunel once, each over its own transaction ID.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func suspendedSendResumesOnProbeAfterLift() async throws {
        try await RuntimeScenario.with(time: .virtual) { scenario in
            // Arrange
            let device = try await scenario.signIn("suspended")
            let older = try await scenario.ownRoom(of: device, named: "older")
            let younger = try await scenario.ownRoom(of: device, named: "younger")
            let awake = try #require(scenario.awake)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            try await Self.waitUntilJoined([older, younger], in: owner.readers)
            let suspension = try await scenario.proxy.addRule(
                ProxyMatch(method: .put, path: #"/send/m\.room\.message/"#),
                .replace(ReplacementResponse(status: 403, body: .json(Self.suspended)), forward: .never))
            let sends = SendSubmitter(submitter: owner.submitter, submissions: OutgoingSubmissions())
            let first = Self.message("older", in: older)
            let second = Self.message("younger", in: younger)
            _ = try await sends.submit(first, origin: .ui)
            try await Self.waitForParks(of: [first], in: owner.readers)
            _ = try await sends.submit(second, origin: .ui)
            try await Self.waitForParks(of: [first, second], in: owner.readers)

            // Act
            var probes: [Int] = []
            for round in 1...2 {
                awake.advanceAwake(by: RetryProfile.maintenance.cap)
                try await Self.waitForSends(of: first.transaction, count: 1 + round, proxy: scenario.proxy)
                try await Self.waitForParks(of: [first], in: owner.readers)
                probes.append(try await Self.sends(of: first.transaction, proxy: scenario.proxy).count)
            }
            let youngerWhileSuspended = try await Self.sends(of: second.transaction, proxy: scenario.proxy).count
            try await scenario.proxy.removeRule(suspension)
            awake.advanceAwake(by: RetryProfile.maintenance.cap)
            try await Self.waitUntilSent([first, second], in: owner.readers)
            let olderSends = try await Self.sends(of: first.transaction, proxy: scenario.proxy)
            let youngerSends = try await Self.sends(of: second.transaction, proxy: scenario.proxy)
            let lifted = owner.restrictions.current
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(probes == [2, 3])
            #expect(youngerWhileSuspended == 1)
            #expect(olderSends.map(\.status) == [403, 403, 403, 200])
            #expect(youngerSends.map(\.status) == [403, 200])
            #expect(lifted == .unrestricted)
        }
    }

    /// The spec's answer to a suspended account's refused action.
    static let suspended: JSONValue = ["errcode": "M_USER_SUSPENDED", "error": "You cannot perform this action while suspended."]

    /// A text message `body` into `room`, as the composer submits it.
    static func message(_ body: String, in room: RoomId) -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try! EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }

    /// The finished `PUT /send` requests of `transaction` at the proxy, in order.
    static func sends(of transaction: TransactionId, proxy: FaultProxy) async throws -> [ProxyLogEntry] {
        try await proxy.log().filter {
            $0.method == "PUT" && $0.path.contains("/send/") && $0.path.hasSuffix(transaction.rawValue) && $0.progress == .finished
        }
    }

    /// Waits until the proxy finished `count` sends of `transaction`.
    static func waitForSends(of transaction: TransactionId, count: Int, proxy: FaultProxy) async throws {
        try await eventually("\(count) sends of \(transaction.rawValue)", timeout: .seconds(60), interval: .milliseconds(50)) {
            try await sends(of: transaction, proxy: proxy).count >= count
        }
    }

    /// Waits until the outgoing item of every send of `sends` is parked `accountRestricted`.
    static func waitForParks(of sends: [SendRoomEventCommand], in readers: ReaderPool) async throws {
        try await eventually("the sends are parked for the restriction", timeout: .seconds(60), interval: .milliseconds(50)) {
            try await states(of: sends, in: readers).allSatisfy { $0 == .parked(.accountRestricted) }
        }
    }

    /// Waits until the outgoing item of every send of `sends` was sent: its intent ended, and the item waits for its
    /// event or is gone because sync placed it.
    static func waitUntilSent(_ sends: [SendRoomEventCommand], in readers: ReaderPool) async throws {
        try await eventually("the sends went out", timeout: .seconds(90), interval: .milliseconds(50)) {
            try await states(of: sends, in: readers).allSatisfy { $0 == nil || $0 == .finished }
        }
    }

    /// The queue states of the outgoing items of `sends`, read from the store; nil for an item it does not hold.
    static func states(of sends: [SendRoomEventCommand], in readers: ReaderPool) async throws -> [OutgoingQueueState?] {
        let repository = OutgoingRepository(readers: readers, submissions: OutgoingSubmissions(), inbox: .none)
        var states: [OutgoingQueueState?] = []
        for send in sends {
            states.append(try await repository.items(in: send.room).first { $0.transaction == send.transaction }?.queue)
        }
        return states
    }

    /// Waits until the store holds every room of `rooms` as joined.
    static func waitUntilJoined(_ rooms: [RoomId], in readers: ReaderPool) async throws {
        try await eventually("the rooms are joined", timeout: .seconds(90), interval: .milliseconds(100)) {
            for room in rooms {
                let membership = try await readers.read { snapshot throws(StoreFailure) in
                    try snapshot.query(RestrictionMembershipProbe.ofRoom, room.rawValue)
                }.value.first
                guard membership == OwnMembership.joined.rawValue else {
                    return false
                }
            }
            return true
        }
    }
}

extension RuntimeScenario {
    /// Creates an unencrypted room as `device`'s user, directly at the server; returns its ID.
    func ownRoom(of device: RuntimeDevice, named name: String) async throws -> RoomId {
        let created = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name), "preset": "private_chat"]),
            bearer: device.user.accessToken
        ).requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try created.document().root.decode(String.self, at: "room_id"))
    }
}

/// The user's own membership code of a room.
private enum RestrictionMembershipProbe: StoreQuery {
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
