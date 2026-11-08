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

/// The bounded waits of `prepareShares` against tuwunel and nio (C31; EI 1.17): a slow server delays only the
/// devices behind it, and a burst of sends right after login all deliver. The bounds run on the scenario's manual
/// clock, so a test reaches one by advancing exactly to it.
@Suite(.scratchDirectory)
struct SharingWaitsIntegrationTests {
    /// Bob already has an Olm channel with Fabric; carol joins later, and the proxy holds Fabric's
    /// `POST /keys/claim` for her device. The next message's shares wait for that claim with exactly the ten-second
    /// bound (ShareBounds.standard) left, and the bound is the clock's next deadline: one millisecond before it nothing
    /// more has gone out. At the bound, with the claim still held, the message goes out (its event is on the wire once
    /// Fabric settled, or the test ends there instead of waiting for a later deadline): bob decrypts it, and carol's
    /// device gets an `m.no_olm` notice instead of blocking the room. When the claim is released, the share completion
    /// sends carol the key from her first index, and carol decrypts the same message from the room's history.
    /// Level L1 (tuwunel, nio).
    @Test
    func blackholedClaimLeavesOtherRecipientsAtTheTenSecondBound() async throws {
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
                let started = scenario.time.continuous.now

                // Act
                let sending = driver.start(try .text("while carol's server is slow"), to: room)
                try await scenario.proxy.awaitPending(.holdsNamed("claim"), .atLeast(1))
                try await scenario.settle()
                let waitAtClaim = driver.waits.all.last
                let bound = scenario.time.sleepers.first
                await scenario.time.advance(by: .seconds(10) - .milliseconds(1))
                try await scenario.settle()
                let eventsBeforeBound = try await scenario.puts(containing: "/send/m.room.encrypted/").count
                await scenario.time.advance(by: .milliseconds(1))
                try await scenario.settle()
                let eventsAtBound = try await scenario.puts(containing: "/send/m.room.encrypted/").count
                guard eventsAtBound == 2 else {
                    sending.cancel()
                    throw BoundFailure.noRoomEventAtTheBound(eventsOnTheWire: eventsAtBound)
                }
                let sent = try await sending.value.sent()
                let elapsed = started.duration(to: scenario.time.continuous.now)
                let heldAtSend = try await scenario.proxy.pending().holds
                try await nio.syncOnce()
                let bobGot = try await nio.waitForMessage(body: "while carol's server is slow")
                _ = try await scenario.proxy.release(name: "claim")
                try await scenario.settle()
                try await carolsNio.syncOnce()
                let session = sent.encrypted.session.sessionId.rawValue
                let lateKey = try await carolsNio.peer.waitForEvent(named: "to_device") { data in
                    (try? data.member("source").member("content").decode(String.self, at: "session_id")) == session
                        && (try? data.member("source").decode(String.self, at: "type")) == "m.room_key"
                }
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let carolGot = try history.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
                return BoundOutcome(
                    sent: sent, waitAtClaim: waitAtClaim, bound: bound, startedAt: started.offset, eventsBeforeBound: eventsBeforeBound, elapsed: elapsed,
                    heldAtSend: heldAtSend, bobGot: bobGot, lateKey: lateKey, carolGot: carolGot)
            }

            // Assert
            await nio.stop()
            await carolsNio.stop()
            let carolsDevice = DeviceAddress(user: carol.userID, device: carol.deviceID)
            #expect(outcome.waitAtClaim == ShareWaitEntry(wait: .olmSessionsClaiming([carolsDevice]), recheck: .onStoreChangeOrAfter(.seconds(10))))
            #expect(outcome.bound?.label == "test.sendDriver.recheck")
            #expect(outcome.bound.map { $0.deadline - outcome.startedAt } == .seconds(10))
            #expect(outcome.eventsBeforeBound == 1)
            #expect(outcome.elapsed == .seconds(10))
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
    @Test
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
            try await nio.syncOnce()
            var received: [PeerEvent] = []
            for body in bodies {
                received.append(try await nio.waitForMessage(body: body))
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

/// Why the bounded-claim test stopped before its assertions.
private enum BoundFailure: Error {
    /// At the bound, with everything settled, the message's event was not on the wire: the send still waits for a
    /// later deadline, which the test never reaches, so it ends here instead of waiting for good.
    case noRoomEventAtTheBound(eventsOnTheWire: Int)
}

/// What the bounded-claim test saw.
private struct BoundOutcome: Sendable {
    /// The message sent at the bound.
    let sent: SentEvent
    /// The last wait the shares answered while the claim was held.
    let waitAtClaim: ShareWaitEntry?
    /// The clock's first sleeper while the claim was held.
    let bound: SleeperInfo?
    /// The continuous clock's offset when the send started.
    let startedAt: Duration
    /// Encrypted room events on the wire one millisecond before the bound.
    let eventsBeforeBound: Int
    /// How far the clock moved from the send's start to its event.
    let elapsed: Duration
    /// The holds of the proxy when the event went out.
    let heldAtSend: [String?]
    /// Bob's decryption of the message.
    let bobGot: PeerEvent
    /// The room key carol's device received after the claim's release.
    let lateKey: PeerEvent
    /// The message in carol's history, if listed.
    let carolGot: JSONView?
}
