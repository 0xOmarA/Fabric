import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The key-distribution outbox against tuwunel and nio (C39; EI 1.18, 4.2 "Key distribution, withheld": nio
/// decrypts after the shares): the room event depends on the to-device intents that carry its keys, and the
/// fault proxy in front of Fabric fails, holds and observes those requests.
@Suite(.scratchDirectory)
struct KeyDistributionIntegrationTests {
    /// The proxy answers the first three `PUT /sendToDevice/m.room.encrypted` with 500: after each the engine's next
    /// deadline is that share's retry, exactly 2 s, 4 s and 8 s away (backbone 4.6, `mustSucceed`, no jitter), and
    /// nothing else sleeps; the share goes out again only when the clock reaches it. The room event's `PUT` is issued
    /// only after the fourth share succeeded, with the same transaction ID throughout, no timer is left once the send
    /// is done, and nio decrypts the message with the key it received. Level L1 (tuwunel, nio).
    @Test
    func roomEventFollowsSuccessfulToDevicePut() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await nio.createRoom(name: "shares", encryption: .encrypted, invite: [scenario.alice.userID])
            try await scenario.joinAsAlice(room)
            try await scenario.device.sync()
            try await nio.syncOnce()
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .put, path: "^/_matrix/client/v3/sendToDevice/m.room.encrypted/"),
                .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN", "error": "injected"])), forward: .never),
                times: 3)

            // Act
            let retried = try await scenario.device.withEngine { engine in
                let sending = SendDriver(device: scenario.device, engine: engine).start(try .text("after the keys"), to: room)
                var retries: [[SleeperInfo]] = []
                for attempt in 1...3 {
                    await scenario.sender.untilRequests(.sendToDevice, atLeast: attempt)
                    try await scenario.settle()
                    let sleepers = scenario.time.sleepers
                    retries.append(sleepers)
                    await scenario.time.advance(by: try #require(scenario.time.nextDeadline).after)
                }
                return RetriedSend(sent: try await sending.value.sent(), retries: retries, sleepersAfter: scenario.time.sleeperCount)
            }
            try await nio.syncOnce()
            let received = try await nio.waitForMessage(body: "after the keys")

            // Assert
            await nio.stop()
            let shares = try await scenario.puts(containing: "/sendToDevice/m.room.encrypted/")
            let events = try await scenario.puts(containing: "/send/m.room.encrypted/")
            #expect(retried.retries.map { $0.map(\.label) } == Array(repeating: ["work.intent.retryTimer"], count: 3))
            #expect(retried.retries.map { $0.map(\.deadline) } == [[.seconds(2)], [.seconds(6)], [.seconds(14)]])
            #expect(retried.sleepersAfter == 0)
            #expect(shares.map(\.status) == [500, 500, 500, 200])
            #expect(Set(shares.map(\.path)).count == 1)
            #expect(events.count == 1)
            #expect((events.first?.index ?? 0) > (shares.last?.index ?? Int.max))
            #expect(retried.sent.outcome == .allDevices)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(try received.data.decode(String.self, at: "event_id") == retried.sent.event.rawValue)
        }
    }

    /// The process dies after the room key's Olm encryption committed and before its `PUT` left (the request is
    /// stopped before it reaches the proxy). The next owner sends the share with the frozen transaction ID and
    /// bytes, the send continues with the session prepared before the kill, and nio decrypts the message.
    /// Level L1 (tuwunel, nio).
    @Test
    func killAfterRoomKeyEncryptionDeliversDecryptable() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let send = IntentID.random()
            let content = try OutgoingContent.text("survives the kill")
            scenario.sender.stopNext(.sendToDevice)
            let killed = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                let task = Task { try await driver.send(content, to: room, send: send) }
                var stopped = scenario.sender.stopped.makeAsyncIterator()
                _ = await stopped.next()
                return task
            }
            _ = await killed.result
            let session = try #require(try await device.outboundSession(of: room))
            let batch = try #require(try await EncryptionInspection.batch(of: session, device: bob.deviceID.rawValue, in: device.store))
            let frozen = try #require(try await EncryptionInspection.frozen(batch, in: device.store))

            // Act
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(content, to: room, send: send).sent()
            }
            try await nio.syncOnce()
            let received = try await nio.waitForMessage(body: "survives the kill")

            // Assert
            await nio.stop()
            let forwarded = scenario.sender.requests(.sendToDevice)
            #expect(forwarded.count == 1)
            #expect(forwarded.first?.target.hasSuffix("/sendToDevice/m.room.encrypted/\(frozen.transaction.rawValue)") == true)
            #expect(try forwarded.first.map { try JSONDocument.parse($0.body).root.value() } == frozen.body)
            #expect(try await scenario.puts(containing: "/sendToDevice/m.room.encrypted/").count == 1)
            #expect(sent.encrypted.session == session)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// A message prepared on the room lane holds the room's session when carol's leave is committed, which marks
    /// it retiring; a call event on the call lane then prepares a new session shared with the remaining member,
    /// and the held message's `encrypt` is refused and prepared again onto that same new session. Both events use
    /// it, carol's device has no share of it, and nio (bob) decrypts both (attack R1-IC-06). Level L1 (tuwunel,
    /// nio).
    @Test
    func callEventAndMessageInOneRoomBothDecrypt() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let nio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await nio.createRoom(name: "lanes", encryption: .encrypted, invite: [scenario.alice.userID, carol.userID])
            try await scenario.joinAsAlice(room)
            try await carolsNio.join(room)
            try await scenario.device.sync()
            try await nio.syncOnce()
            let device = scenario.device
            let message = try OutgoingContent.text("message on the room lane")
            let call = try OutgoingContent.callInvite("call-lanes")
            let messageSend = IntentID.random()

            let result = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                guard case .ready(let held, let outcome) = try await driver.prepare(room, send: messageSend) else {
                    throw SendDriverError.notSent("the message was not prepared")
                }
                _ = try await scenario.raw(.post, "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: .object(JSONObject()), as: carol)
                try await device.sync()

                // Act
                let callEvent = try await driver.send(call, to: room).sent()
                let refused = try await driver.transmit(message, to: room, with: held, outcome: outcome)
                guard case .ready(let session, let newOutcome) = try await driver.prepare(room, send: messageSend),
                    case .sent(let messageEvent) = try await driver.transmit(message, to: room, with: session, outcome: newOutcome)
                else {
                    throw SendDriverError.notSent("the message was not sent after re-preparing")
                }
                return LaneResult(held: held, refused: refused, call: callEvent, message: messageEvent)
            }
            try await nio.syncOnce()
            let receivedMessage = try await nio.waitForMessage(body: "message on the room lane")
            let receivedCall = try await nio.peer.waitForEvent(named: "room_event") { data in
                (try? data.decode(String.self, at: "type")) == "m.call.invite"
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            guard case .sessionReplaced = result.refused else {
                Issue.record("the held message was encrypted with the retired session")
                return
            }
            #expect(result.call.encrypted.session == result.message.encrypted.session)
            #expect(result.call.encrypted.session != result.held)
            #expect(try await EncryptionInspection.shares(of: result.call.encrypted.session, in: device.store) == [bob.deviceID.rawValue: 3])
            #expect(try receivedMessage.data.decode(Bool.self, at: "decrypted"))
            #expect(try receivedCall.data.decode(Bool.self, at: "decrypted"))
        }
    }
}

/// A send whose key share failed three times, with the sleepers seen after each failure.
private struct RetriedSend: Sendable {
    /// The event that went out.
    let sent: SentEvent
    /// The parked sleepers after each failed share, before the clock moved.
    let retries: [[SleeperInfo]]
    /// The sleepers left once the send was done.
    let sleepersAfter: Int
}

/// What the two lanes of `callEventAndMessageInOneRoomBothDecrypt` did.
private struct LaneResult: Sendable {
    /// The session the message was first prepared with.
    let held: OutboundSessionRef
    /// The first transmit of the message.
    let refused: TransmitResult
    /// The call event.
    let call: SentEvent
    /// The message, after re-preparing.
    let message: SentEvent
}
