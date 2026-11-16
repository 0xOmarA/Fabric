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

/// A member whose server failed one device query is asked again, and what is sent meanwhile reaches them (EI 1.14, 1.17,
/// C31; the audit's A-2), against tuwunel and nio: carol joins, and the proxy makes the one `/keys/query` that asks for
/// her list name her server in `failures`, as a passing federation timeout does. Before, she stayed `failing` with no
/// devices until her devices changed or she wrote to this Mac, and nothing alice sent reached her. Her server then
/// recovers, before alice sends.
@Suite(.scratchDirectory)
struct FailingListRecoveryIntegrationTests {
    /// Carol's list fails once. Alice's message goes out without waiting for carol (no bound passes on the clock); the
    /// send asks for carol's list again at once, her server answers, her device gets the message's key late from the
    /// index recorded for her, and her nio decrypts the message.
    @Test
    func aMemberWhoseQueryFailedOnceIsAskedAgainBySendAndReadsTheMessage() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let bobsNio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: bobsNio)
            let device = scenario.device
            try await scenario.settle()
            let server = String(carol.userID.rawValue.drop { $0 != ":" }.dropFirst())
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                .rewrite([.delete(path: "device_keys/\(carol.userID.rawValue)"), .set(path: "failures", value: [JSONKey(server): .object(JSONObject())])]))
            let sentBefore = try await scenario.puts(containing: "/send/m.room.encrypted/").count
            let run = try await device.withEngine { engine in
                try await bobsNio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                let whileFailing = try await Self.listState(of: carol.userID, in: device.store)
                try await scenario.proxy.clearRules()

                // Act
                let sending = SendDriver(device: device, engine: engine).start(try .text("while carol's list failed"), to: room)
                try await scenario.settle()
                let sentAfter = try await scenario.puts(containing: "/send/m.room.encrypted/").count
                await scenario.time.advance(by: .seconds(10))
                try await scenario.settle()
                let sent = try await sending.value.sent()
                await scenario.time.advance(by: .seconds(60))
                try await scenario.settle()
                try await carolsNio.syncOnce()
                let history = try await carolsNio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
                let decrypted = try history.member("events").elements().first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
                    .map { try $0.decode(Bool.self, at: "decrypted") }
                return (whileFailing: whileFailing, sent: sent, sentAfter: sentAfter, decrypted: decrypted)
            }
            let whileFailing = run.whileFailing
            let sent = run.sent
            let sentAfter = run.sentAfter
            let afterwards = try await Self.listState(of: carol.userID, in: device.store)

            // Assert
            await bobsNio.stop()
            await carolsNio.stop()
            if case .failing = whileFailing {
            } else {
                Issue.record("carol's list is not failing while her server fails: \(String(describing: whileFailing))")
            }
            #expect(sentAfter == sentBefore + 1)
            guard case .withheldFrom(let withheld) = sent.outcome else {
                Issue.record("the message went to every device although carol's list failed: \(sent.outcome)")
                return
            }
            #expect(withheld.contains(WithheldDevice(user: carol.userID, target: .allDevices, code: .noOlm)))
            #expect(run.decrypted == true)
            if case .fresh = afterwards {
            } else {
                Issue.record("carol's list is not fresh after the send asked again: \(String(describing: afterwards))")
            }
        }
    }

    /// While a send's new ask for carol's failed list is still out (her server holds the query), a second message goes
    /// out at once too: a list asked again after its server failed never holds a message back for the send's bound.
    @Test
    func aListAskedAgainAfterAFailureHoldsNoSend() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let carol = try await scenario.register("carol")
            let bobsNio = try await scenario.nio(bob)
            let carolsNio = try await scenario.nio(carol)
            let room = try await scenario.encryptedRoom(createdBy: bobsNio)
            let device = scenario.device
            try await scenario.settle()
            let server = String(carol.userID.rawValue.drop { $0 != ":" }.dropFirst())
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                .rewrite([.delete(path: "device_keys/\(carol.userID.rawValue)"), .set(path: "failures", value: [JSONKey(server): .object(JSONObject())])]))
            let before = try await scenario.puts(containing: "/send/m.room.encrypted/").count
            let counts = try await device.withEngine { engine in
                try await bobsNio.invite(carol.userID, to: room)
                try await carolsNio.syncOnce()
                try await carolsNio.join(room)
                try await carolsNio.syncOnce()
                try await device.sync()
                try await scenario.settle()
                try await scenario.proxy.clearRules()
                _ = try await scenario.proxy.addRule(
                    ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"), .hold(name: "query", until: .release))

                // Act
                let driver = SendDriver(device: device, engine: engine)
                let first = driver.start(try .text("first while asked again"), to: room)
                try await scenario.settle()
                let afterFirst = try await scenario.puts(containing: "/send/m.room.encrypted/").count
                let second = driver.start(try .text("second while asked again"), to: room)
                try await scenario.settle()
                let afterSecond = try await scenario.puts(containing: "/send/m.room.encrypted/").count
                await scenario.time.advance(by: .seconds(10))
                try await scenario.settle()
                try await scenario.proxy.clearRules()
                _ = try await scenario.proxy.release(name: "query")
                try await scenario.settle()
                _ = try await first.value.sent()
                _ = try await second.value.sent()
                return [afterFirst - before, afterSecond - before]
            }

            // Assert
            await bobsNio.stop()
            await carolsNio.stop()
            #expect(counts == [1, 2])
        }
    }

    /// `user`'s list state in `store`.
    static func listState(of user: UserId, in store: E2EEStore) async throws -> DeviceListState? {
        try await store.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(user), case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
                return nil
            }
            return record.listState
        }
    }
}
