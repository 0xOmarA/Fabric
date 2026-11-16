import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The keys a repaired Olm channel owes go out by themselves (EI 1.15, C37; the audit's B-2), against tuwunel and nio.
/// A repair resets the peer device's shares of the room's active session to `pending`; before, only this account's next
/// send in that room handed them out, so a person who did not write again left the peer unable to read what was sent.
@Suite(.scratchDirectory)
struct RepairedChannelSharesIntegrationTests {
    /// Alice writes once, so Bob's nio device holds her session. The Mac then loses its Olm sessions, and Bob's next room
    /// key arrives over the session the Mac no longer has: the Mac repairs the channel (one claim, `m.dummy`). Alice sends
    /// nothing more, and nio still receives her session's key again over the new channel, after the dummy.
    /// Level L1 (tuwunel, nio).
    @Test
    func aRepairedChannelGetsTheKeysItOwesWithoutAnotherSend() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("before the loss"), to: room).sent()
            }
            try await nio.syncOnce()
            _ = try await nio.waitForMessage(body: "before the loss")
            let session = try #require(try await device.outboundSession(of: room)).sessionId.rawValue
            let before = Self.roomKeys(of: session, in: nio)
            try await ShareInspection.deleteOlmSessions(in: device.store)
            _ = try await nio.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            try await nio.sendText("after the loss", to: room)

            // Act
            let repaired = try await device.sync()
            try await device.settle()
            try await nio.syncOnce()
            _ = try await nio.peer.waitForEvent(named: "to_device") { data in (try? data.decode(String.self, at: "type")) == "DummyEvent" }
            let after = Self.roomKeys(of: session, in: nio)

            // Assert
            await nio.stop()
            #expect(sent.encrypted.session.sessionId.rawValue == session)
            #expect(repaired.summary.undecryptable == 1)
            #expect(before == 1)
            #expect(after == 2, "the repaired channel's key waits for Alice's next send")
        }
    }

    /// The process ends after the repaired channel's `m.dummy` was delivered and before the key it owes went out: the
    /// proxy holds the dummy while the test arms a stop of the next to-device request, so the share the repair queues is
    /// frozen and stopped before it leaves, as a killed process leaves it. nio has the dummy and not the key; the next
    /// launch sends the key with no send of Alice's. Level L1 (tuwunel, nio).
    @Test
    func aKeyOwedWhenTheProcessEndsAfterTheRepairGoesOutAtTheNextLaunch() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            _ = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("before the loss"), to: room).sent()
            }
            try await nio.syncOnce()
            _ = try await nio.waitForMessage(body: "before the loss")
            let session = try #require(try await device.outboundSession(of: room)).sessionId.rawValue
            try await ShareInspection.deleteOlmSessions(in: device.store)
            _ = try await nio.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            try await nio.sendText("after the loss", to: room)
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .put, path: "^/_matrix/client/v3/sendToDevice/m.room.encrypted/"), .hold(name: "dummy", until: .release),
                times: 1)
            try await device.sync()

            // Act
            try await device.withEngine { _ in
                try await scenario.proxy.awaitPending(.holdsNamed("dummy"), .atLeast(1))
                scenario.sender.stopNext(.sendToDevice)
                var stopped = scenario.sender.stopped.makeAsyncIterator()
                _ = try await scenario.proxy.release(name: "dummy")
                _ = await stopped.next()
            }
            try await nio.syncOnce()
            _ = try await nio.peer.waitForEvent(named: "to_device") { data in (try? data.decode(String.self, at: "type")) == "DummyEvent" }
            let beforeRelaunch = Self.roomKeys(of: session, in: nio)
            try await device.settle()
            try await nio.syncOnce()
            let afterRelaunch = Self.roomKeys(of: session, in: nio)

            // Assert
            await nio.stop()
            #expect(beforeRelaunch == 1, "the key went out before the process ended")
            #expect(afterRelaunch == 2, "the key the repair owed was lost with the process")
        }
    }

    /// How many room keys of `session` from Alice nio has received.
    static func roomKeys(of session: String, in nio: NioPeer) -> Int {
        nio.peer.events(named: "to_device").filter { event in
            (try? event.data.decode(String.self, at: "type")) == "RoomKeyEvent"
                && (try? event.data.member("content").decode(String.self, at: "session_id")) == session
        }.count
    }
}
