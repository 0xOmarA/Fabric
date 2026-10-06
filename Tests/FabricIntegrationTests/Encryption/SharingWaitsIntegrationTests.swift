import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The bounded waits of `prepareShares` against tuwunel and nio (C31; EI 1.17): a slow server delays only the
/// devices behind it, and a burst of sends right after login all deliver.
@Suite(.scratchDirectory)
struct SharingWaitsIntegrationTests {
    /// Bob already has an Olm channel with Fabric; carol joins later, and the proxy holds Fabric's
    /// `POST /keys/claim` for her device. The next message goes out once the ten-second bound expires, while the
    /// claim is still held: bob decrypts it, and carol's device gets an `m.no_olm` notice instead of blocking
    /// the room. When the claim is released, the share completion sends carol the key from her first index, and
    /// carol decrypts the same message from the room's history. Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func blackholedClaimDoesNotDelayOtherRecipients() async throws {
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
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/claim$"), .hold(name: "claim", until: .release))
                let started = ContinuousClock.now

                // Act
                let sent = try await driver.send(try .text("while carol's server is slow"), to: room).sent()
                let elapsed = ContinuousClock.now - started
                let held = try await scenario.proxy.pending().holds
                try await nio.syncOnce()
                let bobGot = try await nio.waitForMessage(body: "while carol's server is slow")
                _ = try await scenario.proxy.release(name: "claim")
                _ = try await carolsNio.peer.send("start_sync", ["timeout_ms": .number(JSONNumber(1_000))])
                let session = sent.encrypted.session.sessionId.rawValue
                let lateKey = try await carolsNio.peer.waitForEvent(named: "to_device", timeout: .seconds(60)) { data in
                    (try? data.member("source").member("content").decode(String.self, at: "session_id")) == session
                        && (try? data.member("source").decode(String.self, at: "type")) == "m.room_key"
                }
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let carolGot = try history.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
                return WaitOutcome(sent: sent, elapsed: elapsed, heldAtSend: held, bobGot: bobGot, lateKey: lateKey, carolGot: carolGot)
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            #expect(outcome.elapsed >= .seconds(10))
            #expect(outcome.elapsed < .seconds(30))
            #expect(outcome.heldAtSend == ["claim"])
            #expect(outcome.sent.outcome == .withheldFrom([WithheldDevice(user: carol.userID, target: .device(carol.deviceID), code: .noOlm)]))
            #expect(try outcome.bobGot.data.decode(Bool.self, at: "decrypted"))
            #expect(try outcome.lateKey.data.decode(String.self, at: "sender") == scenario.alice.userID.rawValue)
            let carolGot = try #require(outcome.carolGot)
            #expect(try carolGot.decode(Bool.self, at: "decrypted"))
            #expect(try carolGot.decode(String.self, at: "body") == "while carol's server is slow")
        }
    }

    /// Right after login, before Fabric's keys are published or bob's list queried, ten messages are sent within
    /// two seconds of each other: all ten go out on one session at indices 0 to 9, Fabric claims bob's key once,
    /// and nio decrypts every one in order. Level L1 (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func tenMessagesInFirstTwoSecondsAfterLoginAllDeliver() async throws {
        try await EncryptionScenario.with(keys: .duringTest) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await nio.createRoom(name: "burst", encryption: .encrypted, invite: [scenario.alice.userID])
            try await scenario.joinAsAlice(room)
            try await scenario.device.sync()
            let device = scenario.device
            let bodies = (1...10).map { "burst message \($0)" }

            // Act
            let sent = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                var sent: [SentEvent] = []
                for body in bodies {
                    sent.append(try await driver.send(try .text(body), to: room).sent())
                }
                return sent
            }
            _ = try await nio.peer.send("start_sync", ["timeout_ms": .number(JSONNumber(1_000))])
            var received: [PeerEvent] = []
            for body in bodies {
                received.append(try await nio.waitForMessage(body: body, timeout: .seconds(60)))
            }

            // Assert
            await nio.stop()
            #expect(Set(sent.map(\.encrypted.session)).count == 1)
            #expect(sent.map(\.encrypted.index) == Array(0..<10))
            #expect(scenario.sender.requests(.claimKeys).count == 1)
            #expect(try received.map { try $0.data.decode(Bool.self, at: "decrypted") } == Array(repeating: true, count: 10))
            #expect(try received.map { try $0.data.decode(String.self, at: "event_id") } == sent.map(\.event.rawValue))
        }
    }
}

/// What the slow-claim test observed.
private struct WaitOutcome: Sendable {
    /// The message sent while the claim was held.
    let sent: SentEvent
    /// How long its send took.
    let elapsed: Duration
    /// The proxy's held responses when it went out.
    let heldAtSend: [String?]
    /// Bob's decryption of it.
    let bobGot: PeerEvent
    /// The late room key carol received after the release.
    let lateKey: PeerEvent
    /// The message in carol's history afterwards, decrypted with that key.
    let carolGot: JSONView?
}
