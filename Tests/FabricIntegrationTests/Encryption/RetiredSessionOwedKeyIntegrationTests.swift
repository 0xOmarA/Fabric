import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A room's key that is replaced while a device is still owed it (the audit's A-1), against tuwunel and nio, in the order
/// the test forces: carol's key claim is held past the send's 10 s bound, so the first message goes with an `m.no_olm`
/// notice to her device, worded "the key follows"; then the room's key is replaced (as a restart, a leave or the message
/// limit replace it) and a second message goes on the new key; only then does the claim answer. Before, the replacement
/// deleted the old key with its owed share, and carol could never read the first message.
@Suite(.scratchDirectory)
struct RetiredSessionOwedKeyIntegrationTests {
    /// Carol's device gets the first session's key late, from its recorded index, after that session was replaced, and
    /// her nio decrypts the first message; the second message reaches her too. The replaced session owes no one then, and
    /// is still kept, for the week a replaced session is kept for the devices it was sent to: one that loses the key and
    /// asks again gets it (the lead's item 2 of 2026-11-23).
    @Test
    func aReplacedKeyStillOwedToADeviceReachesItWhenItsClaimAnswers() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device

            let outcome = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                try await nio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"), .hold(name: "claim", until: .release))

                // Act
                let firstSending = driver.start(try .text("owed to carol"), to: room)
                try await scenario.proxy.awaitPending(.holdsNamed("claim"), .atLeast(1))
                try await scenario.settle()
                await scenario.time.advance(by: .seconds(10))
                try await scenario.settle()
                let first = try await firstSending.value.sent()
                try await Self.retire(room, in: device.store)
                let secondSending = driver.start(try .text("on the new key"), to: room)
                try await scenario.settle()
                await scenario.time.advance(by: .seconds(10))
                try await scenario.settle()
                let second = try await secondSending.value.sent()
                let keptWhileOwed = try await Self.retired(first.encrypted.session, in: device.store)
                _ = try await scenario.proxy.release(name: "claim")
                try await scenario.settle()
                try await carolsNio.syncOnce()
                let session = first.encrypted.session.sessionId.rawValue
                let lateKey = carolsNio.peer.events(named: "to_device").first { event in
                    (try? event.data.member("source").member("content").decode(String.self, at: "session_id")) == session
                        && (try? event.data.member("source").decode(String.self, at: "type")) == "m.room_key"
                }
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let events = try history.member("events").elements()
                let firstAtCarol = events.first { (try? $0.decode(String.self, at: "event_id")) == first.event.rawValue }
                let secondAtCarol = events.first { (try? $0.decode(String.self, at: "event_id")) == second.event.rawValue }
                try await scenario.settle()
                let keptAfterwards = try await Self.retired(first.encrypted.session, in: device.store)
                return Outcome(
                    first: first, second: second, keptWhileOwed: keptWhileOwed, lateKey: lateKey, firstAtCarol: firstAtCarol,
                    secondAtCarol: secondAtCarol, keptAfterwards: keptAfterwards)
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(outcome.first.outcome == .withheldFrom([WithheldDevice(user: carol.userID, target: .device(carol.deviceID), code: .noOlm)]))
            #expect(outcome.second.encrypted.session.sessionId != outcome.first.encrypted.session.sessionId)
            #expect(outcome.keptWhileOwed)
            let lateKey = try #require(outcome.lateKey)
            #expect(try lateKey.data.decode(String.self, at: "sender") == scenario.alice.userID.rawValue)
            let firstAtCarol = try #require(outcome.firstAtCarol)
            #expect(try firstAtCarol.decode(Bool.self, at: "decrypted"))
            #expect(try firstAtCarol.decode(String.self, at: "body") == "owed to carol")
            let secondAtCarol = try #require(outcome.secondAtCarol)
            #expect(try secondAtCarol.decode(Bool.self, at: "decrypted"))
            #expect(outcome.keptAfterwards)
        }
    }

    /// The room's key is replaced twice while carol's claim is held, so two replaced sessions owe her their keys at once.
    /// The held claim outlives the app's wait for it and times out; once her server answers again, the claim's own retry
    /// opens her channel, with no send after, and that one channel serves every session that owes her (`OwedShareWake`,
    /// the audit's B-3), the replaced two included, and every message reaches her. Time moves in steps under the
    /// request's 30 s deadline, so the retry reaches the server.
    @Test
    func twoReplacedKeysOwedAtOnceBothReachTheDevice() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device

            let read = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                try await nio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"), .hold(name: "claim", until: .release))
                let send: (String) async throws -> SentEvent = { text in
                    let sending = driver.start(try .text(text), to: room)
                    try await scenario.settle()
                    await scenario.time.advance(by: .seconds(10))
                    try await scenario.settle()
                    return try await sending.value.sent()
                }

                // Act
                let first = try await send("first owed")
                try await Self.retire(room, in: device.store)
                let second = try await send("second owed")
                try await Self.retire(room, in: device.store)
                let third = try await send("third")
                try await scenario.proxy.clearRules()
                _ = try await scenario.proxy.release(name: "claim")
                try await scenario.settle()
                try await scenario.advance(by: .seconds(600))
                try await carolsNio.syncOnce()
                let keys = Set(carolsNio.peer.events(named: "to_device").compactMap { event -> String? in
                    guard (try? event.data.member("source").decode(String.self, at: "type")) == "m.room_key" else {
                        return nil
                    }
                    return try? event.data.member("source").member("content").decode(String.self, at: "session_id")
                })
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let events = try history.member("events").elements()
                return try [first, second, third].map { sent in
                    let event = events.first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
                    return OwedRead(
                        keyArrived: keys.contains(sent.encrypted.session.sessionId.rawValue),
                        decrypted: try event?.decode(Bool.self, at: "decrypted") ?? false)
                }
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(read == Array(repeating: OwedRead(keyArrived: true, decrypted: true), count: 3))
        }
    }

    /// Carol's device list is held past the send's 10 s bound, so the first message goes with carol a deferred
    /// recipient; the room's key is then replaced and a second message goes; only then does her list arrive. The list's
    /// arrival wakes the replaced key that still owes her (`DeferredShareWake` reads the kept keys too), her device gets
    /// it from her recorded index, and she reads the first message as well as the second.
    @Test
    func aMemberWhoseListArrivesAfterTheKeyWasReplacedGetsTheKeptKey() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device

            let read = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"), .hold(name: "query", until: .release))
                try await nio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                let send: (String) async throws -> SentEvent = { text in
                    let sending = driver.start(try .text(text), to: room)
                    try await scenario.settle()
                    await scenario.time.advance(by: .seconds(10))
                    try await scenario.settle()
                    return try await sending.value.sent()
                }

                // Act
                let first = try await send("deferred for carol")
                try await Self.retire(room, in: device.store)
                let second = try await send("on the new key")
                let keptWhileDeferred = try await Self.retired(first.encrypted.session, in: device.store)
                try await scenario.proxy.clearRules()
                _ = try await scenario.proxy.release(name: "query")
                try await scenario.settle()
                try await scenario.advance(by: .seconds(600))
                try await carolsNio.syncOnce()
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let events = try history.member("events").elements()
                let decrypted = try [first, second].map { sent in
                    let event = events.first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
                    return try event?.decode(Bool.self, at: "decrypted") ?? false
                }
                return (first.outcome, keptWhileDeferred, decrypted)
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(read.0 == .withheldFrom([WithheldDevice(user: carol.userID, target: .allDevices, code: .noOlm)]))
            #expect(read.1)
            #expect(read.2 == [true, true])
        }
    }

    /// Carol's server fails her device query (the answer names it in `failures`), so she is a deferred recipient of the
    /// first key and of the second, whose sends' own late shares ran after those failed queries and found no list; the
    /// first key is replaced before the second message, and the second is then marked for replacement with no send after
    /// it, so no usable key of the room awaits her. Her server recovers and her list is asked again: only the
    /// list-arrival wake can reach the kept first key (`DeferredRecipientStore.sessions(awaiting:)` reads the kept keys),
    /// and she reads the first message.
    @Test
    func aListArrivingWhenOnlyReplacedKeysAwaitTheMemberReachesThem() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device

            let read = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                let server = String(carol.userID.rawValue.drop { $0 != ":" }.dropFirst())
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                    .rewrite([.delete(path: "device_keys/\(carol.userID.rawValue)"), .set(path: "failures", value: [JSONKey(server): .object(JSONObject())])]))
                try await nio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                let send: (String) async throws -> SentEvent = { text in
                    let sending = driver.start(try .text(text), to: room)
                    try await scenario.settle()
                    await scenario.time.advance(by: .seconds(10))
                    try await scenario.settle()
                    return try await sending.value.sent()
                }

                // Act
                let first = try await send("deferred on the first key")
                try await Self.retire(room, in: device.store)
                _ = try await send("on the second key")
                try await Self.retire(room, in: device.store)
                try await scenario.proxy.clearRules()
                try await EncryptionInspection.markDirty(carol.userID, device: device)
                try await scenario.settle()
                try await scenario.advance(by: .seconds(600))
                try await carolsNio.syncOnce()
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let event = try history.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == first.event.rawValue }
                return try event?.decode(Bool.self, at: "decrypted") ?? false
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(read)
        }
    }

    /// Carol's server refuses every claim for her device, so she never gets a channel: the replaced session waits for
    /// her a week of homeserver time and no longer; the room's next replacement after that discards it with her owed
    /// share, while a session replaced since is kept. A refused claim is not retried, so nothing is on the wire while
    /// the week passes in one step and no request is cut by it. The send a week later asks for the stale lists once:
    /// the clock had moved a week past the server's `Date`, and a list stamped with that `Date` alone counted as stale
    /// again the moment it arrived, so the send asked over and over until real time caught up (the run that went past
    /// the stall watch).
    @Test
    func aReplacedKeyWaitsAWeekForItsOwedDeviceAndNoLonger() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device

            let kept = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                _ = try await driver.send(try .text("before carol"), to: room).sent()
                try await nio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"),
                    .replace(ReplacementResponse(status: 400, body: .json(["errcode": "M_UNKNOWN", "error": "refused"])), forward: .never))
                let send: (String) async throws -> SentEvent = { text in
                    let sending = driver.start(try .text(text), to: room)
                    try await scenario.settle()
                    await scenario.time.advance(by: .seconds(10))
                    try await scenario.settle()
                    return try await sending.value.sent()
                }

                // Act
                let first = try await send("owed to carol")
                try await Self.retire(room, in: device.store)
                let second = try await send("on the second key")
                let firstAfterADay = try await Self.retired(first.encrypted.session, in: device.store)
                let claimsBeforeTheWeek = try await OwedKeyClaimIntegrationTests.claims(in: scenario)
                await scenario.time.advance(by: .seconds(7 * 24 * 3_600))
                try await scenario.settle()
                let claimsInTheWeek = try await OwedKeyClaimIntegrationTests.claims(in: scenario) - claimsBeforeTheWeek
                try await Self.retire(room, in: device.store)
                let queriesBefore = try await scenario.proxy.log().filter { $0.path.hasSuffix("/keys/query") }.count
                let roundsBefore = scenario.settleRounds.total
                _ = try await send("a week later")
                let settleRounds = scenario.settleRounds.total - roundsBefore
                let queriesInTheSend = try await scenario.proxy.log().filter { $0.path.hasSuffix("/keys/query") }.count - queriesBefore
                let firstAfterAWeek = try await Self.retired(first.encrypted.session, in: device.store)
                let firstShares = try await EncryptionInspection.shares(of: first.encrypted.session, in: device.store)
                let secondAfterAWeek = try await Self.retired(second.encrypted.session, in: device.store)
                return (
                    kept: [firstAfterADay, firstAfterAWeek, firstShares.isEmpty, secondAfterAWeek], claimsInTheWeek: claimsInTheWeek,
                    queriesInTheSend: queriesInTheSend, settleRounds: settleRounds)
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(kept.kept == [true, false, true, true])
            #expect(kept.claimsInTheWeek == 0)
            #expect(kept.queriesInTheSend <= 2)
            #expect(kept.settleRounds <= 10)
        }
    }

    /// Whether a message's key reached carol's nio, and whether it decrypted the message.
    struct OwedRead: Equatable, Sendable {
        /// The `m.room_key` of the message's session arrived.
        let keyArrived: Bool
        /// nio decrypted the message.
        let decrypted: Bool
    }

    /// What the test saw.
    struct Outcome: Sendable {
        /// The first message's send.
        let first: SentEvent
        /// The second message's send.
        let second: SentEvent
        /// Whether the replaced session was kept while carol was owed its key.
        let keptWhileOwed: Bool
        /// The late `m.room_key` at carol's nio, if her sync delivered one.
        let lateKey: PeerEvent?
        /// The first message as carol's nio reads it.
        let firstAtCarol: JSONView?
        /// The second message as carol's nio reads it.
        let secondAtCarol: JSONView?
        /// Whether the replaced session was still kept once nothing was owed.
        let keptAfterwards: Bool
    }

    /// Marks `room`'s outbound session retiring, as a restart, a leave or the message limit does; the next send replaces it.
    static func retire(_ room: RoomId, in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(RetireRoomOutbound.room, try txn.intern(room), effect: .bookkeeping)
        }
    }

    /// Whether `session` is kept as a retired session.
    static func retired(_ session: OutboundSessionRef, in store: E2EEStore) async throws -> Bool {
        try await store.read { txn throws(StoreFailure) in
            try !txn.query(RetiredCount.of, session.sessionId.rawValue).isEmpty
        }
    }
}

/// Marks a room's outbound session retiring.
private enum RetireRoomOutbound: StoreStatement {
    /// By room.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL: `retirement` 2 is `SessionRetirement.retiring`.
    var sql: StaticString { "UPDATE outbound_megolm SET retirement = 2 WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One row when a retired session is kept.
private enum RetiredCount: StoreQuery {
    /// By session.
    case of

    /// The session ID.
    typealias Bindings = String
    /// The session ID back.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT session_id FROM retired_outbound WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
