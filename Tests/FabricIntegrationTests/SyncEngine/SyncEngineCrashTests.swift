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

/// BB-A4, single-process variant: the sync batch is atomic at every crash point of the pipeline. Each point is armed
/// to fail once (the in-process stand-in for a kill: the failing transaction rolls back, or the committed units stay
/// and the response is dropped), and the engine must converge with every message decrypted exactly once and the
/// stored position past every event it applied. Weaker scope than the system variant of W10.3: one runtime, the
/// `fail` action instead of `SIGKILL`, no ledger, so "presented once" is not checked here. Counterparts: Bob is a nio
/// peer whose Megolm keys reach Alice over Olm; tuwunel's answer for the stored position is the position oracle.
@Suite(.scratchDirectory)
struct SyncEngineCrashTests {
    /// Six crash points, each armed while a response with 600 to-device events (two units) and two of Bob's encrypted
    /// messages is applied; after each, the engine converges.
    @Test(.engineGate(.exclusive), .reservedServerSlots(1), .timeLimit(.minutes(8)))
    func syncBatchIsAtomicAtEveryCrashPoint() async throws {
        try await EngineFixture.with(suite: "w61-crash", gate: .exclusive) { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            try await owner.publishDeviceKeys()
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 1 }
            let points = [
                CrashPointRule(name: "sync.afterParse", index: .any, action: .fail),
                CrashPointRule(name: "e2ee.afterToDevice", index: .exactly(0), action: .fail),
                CrashPointRule(name: "sync.afterSegment", index: .exactly(0), action: .fail),
                CrashPointRule(name: "sync.afterSegment", index: .exactly(1), action: .fail),
                CrashPointRule(name: "sync.beforeCommit", index: .any, action: .fail),
                CrashPointRule(name: "sync.afterCommitBeforePublish", index: .any, action: .fail),
            ]
            var messages: [CrashMessage] = []
            var fired: [Bool] = []

            // Act
            for (iteration, point) in points.enumerated() {
                for part in ["a", "b"] {
                    let text = "iteration \(iteration) \(part)"
                    messages.append(CrashMessage(event: try await bob.sendText(text, to: room), text: text))
                }
                try await CrashTraffic.pings(600, from: bob, to: fixture)
                fired.append(try await CrashTraffic.converge(owner: owner, point: point, until: messages))
            }
            let sent = messages
            let bodies = try await owner.read { snapshot throws(StoreFailure) in
                var bodies: [String?] = []
                for message in sent {
                    bodies.append(try EngineProbes.decryptedBody(message.event, snapshot))
                }
                return bodies
            }
            let decryptions = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(DecryptionCountProbe.all, NoBindings()).first ?? 0 }
            let undecryptable = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(UndecryptableCountProbe.all, NoBindings()).first ?? 0 }
            let position = try #require(try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot) })
            let replay = try await CrashTraffic.timeline(after: position, room: room, fixture: fixture)
            await bob.stop()

            // Assert
            #expect(fired == Array(repeating: true, count: points.count))
            #expect(bodies == messages.map(\.text))
            #expect(decryptions == Int64(messages.count))
            #expect(undecryptable == 0)
            #expect(Set(replay).isDisjoint(with: messages.map(\.event.rawValue)))
            await owner.release()
        }
    }
}

/// One of Bob's messages and its text.
struct CrashMessage: Sendable {
    /// The event.
    let event: EventId
    /// Its text.
    let text: String
}

/// Traffic and convergence of the crash test.
enum CrashTraffic {
    /// Sends `count` plaintext to-device events from `peer` to Alice's device.
    static func pings(_ count: Int, from peer: NioPeer, to fixture: EngineFixture) async throws {
        let alice = fixture.net.alice
        for index in 0..<count {
            let body: JSONValue = ["messages": [JSONKey(alice.userID.rawValue): [JSONKey(alice.deviceID.rawValue): ["n": .number(JSONNumber(index))]]]]
            _ = try await fixture.net.instance.request(
                RawAdminRequest(method: .put, path: "/_matrix/client/v3/sendToDevice/org.example.ping/\(UUID().uuidString)", body: body), as: peer.account
            ).requiring(status: 200..<300, path: "sendToDevice")
        }
    }

    /// Arms `point`, runs an engine until the point fired (an injected failure made it back off), disarms it, and runs
    /// on until every message of `messages` is decrypted; returns whether the point fired.
    static func converge(owner: EngineOwner, point: CrashPointRule, until messages: [CrashMessage]) async throws -> Bool {
        let observer = RecordingSyncObserver()
        let stop = SyncStopSwitch()
        CrashPoints.arm(point)
        let task = owner.start(owner.parts(observer: observer, time: .system), stop: stop)
        do {
            try await eventually("the crash point fires", timeout: .seconds(60)) {
                observer.activities.contains(.backingOff(.failure(.localFault)))
            }
        } catch {
            CrashPoints.disarm(name: point.name)
            stop.request(.terminating)
            _ = try? await task.value
            return false
        }
        CrashPoints.disarm(name: point.name)
        let events = messages.map(\.event)
        try await eventually("every message decrypts", timeout: .seconds(60)) {
            try await owner.read { snapshot throws(StoreFailure) in
                for event in events where try EngineProbes.decryptedBody(event, snapshot) == nil {
                    return false
                }
                return true
            }
        }
        stop.request(.terminating)
        _ = try await task.value
        return true
    }

    /// The event IDs tuwunel's answer for `since` carries in `room`'s timeline (empty when nothing new happened).
    static func timeline(after since: SyncToken, room: RoomId, fixture: EngineFixture) async throws -> [String] {
        let response = try await fixture.net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["since": since.rawValue, "timeout": "0"]), as: fixture.net.alice
        ).requiring(status: 200..<300, path: "sync")
        let root = try response.document().root
        guard let events = root["rooms"]?["join"]?[JSONKey(room.rawValue)]?["timeline"]?["events"] else {
            return []
        }
        return try events.elements().map { try $0.decode(String.self, at: "event_id") }
    }
}

/// The decryption rows.
enum DecryptionCountProbe: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM decrypted_event" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The undecryptable rows.
enum UndecryptableCountProbe: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM undecryptable" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
