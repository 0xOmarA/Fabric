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

/// The encryption state and the store under encrypted sends against tuwunel and nio (C15, C62; EI 1.17): a room
/// once seen encrypted is never sent to in clear, and a corrupt crypto row stops encrypted sends with a typed
/// failure instead of sending without keys.
@Suite(.scratchDirectory)
struct EncryptionStateIntegrationTests {
    /// After a message went out, the room's outbound session row is overwritten with bytes that do not
    /// authenticate. The next send's `prepareShares` fails with `corruptRow` naming the row, `encrypt` with the
    /// earlier session fails the same way, and nothing more reaches the server: no room event and no room key.
    /// Level L1 (tuwunel, nio; store hook).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func corruptStoreStopsEncryptedSends() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let service = device.service
            let first = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("before the corruption"), to: room).sent()
            }
            try await EncryptionInspection.corruptOutboundSession(of: room, in: device.store)
            let content = try OutgoingContent.text("after the corruption")

            // Act
            let prepared = await Self.storeFailure {
                try await device.withEngine { engine in
                    try await SendDriver(device: device, engine: engine).send(content, to: room)
                }
            }
            let encrypted = try await device.store.write { txn throws(StoreFailure) -> EncryptFailure? in
                do throws(EncryptFailure) {
                    _ = try service.encrypt(room: room, purpose: .roomEvent, content: content, prepared: first.encrypted.session, in: &txn)
                    return nil
                } catch {
                    return error
                }
            }

            // Assert
            await nio.stop()
            guard case .corruptRow(let location) = prepared else {
                Issue.record("prepareShares did not fail with corruptRow: \(String(describing: prepared))")
                return
            }
            #expect(location.column.hasPrefix("outbound_megolm"))
            #expect(encrypted == .store(.corruptRow(location)))
            #expect(try await scenario.puts(containing: "/send/").count == 1)
            #expect(try await scenario.puts(containing: "/sendToDevice/").count == 1)
        }
    }

    /// The room is seen encrypted; then the stream restarts and the proxy serves a complete state snapshot from
    /// which `m.room.encryption` was removed. DC keeps the room encrypted and records the downgrade warning, and
    /// an image, a reaction and a text all go out as `m.room.encrypted`, which nio decrypts; no plaintext event
    /// reaches the server (C62). Level L1 (tuwunel, nio, proxy).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func strippedEncryptionStateNeverSendsPlaintext() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let target = try await nio.sendText("react to me", to: room)
            let fresh = try await scenario.raw(.get, "/_matrix/client/v3/sync", as: scenario.alice)
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$"),
                .replace(ReplacementResponse(status: 200, body: .json(StrippedSync.withoutEncryptionState(fresh))), forward: .never),
                times: 1)
            scenario.device.resetPosition()
            try await scenario.device.sync()
            let device = scenario.device
            let contents = [try OutgoingContent.image("image after the strip"), try .reaction("👍", to: target), try .text("text after the strip")]

            // Act
            let sent = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                var results: [SendResult] = []
                for content in contents {
                    results.append(try await driver.send(content, to: room))
                }
                return results
            }
            _ = try await nio.peer.send("start_sync", ["timeout_ms": .number(JSONNumber(1_000))])
            _ = try await nio.waitForMessage(body: "text after the strip", timeout: .seconds(60))
            let ids = try sent.map { try $0.sent().event.rawValue }
            let seen = ["room_message", "room_event", "undecryptable"].flatMap { nio.peer.events(named: $0) }.filter { event in
                (try? event.data.decode(String.self, at: "event_id")).map(ids.contains) ?? false
            }

            // Assert
            await nio.stop()
            guard case .encrypted(_, let downgrade) = try await device.encryption(of: room) else {
                Issue.record("the room is no longer encrypted")
                return
            }
            #expect(downgrade == .encryptionStateMissingOrInvalid)
            #expect(try sent.map { try $0.sent().encrypted.eventType.rawValue } == Array(repeating: "m.room.encrypted", count: 3))
            let roomPuts = try await scenario.puts(containing: "/send/")
            #expect(roomPuts.count == 3)
            #expect(roomPuts.allSatisfy { $0.path.contains("/send/m.room.encrypted/") })
            #expect(Set(seen.map(\.name)).isSubset(of: ["room_message", "room_event"]))
            #expect(Set(try seen.map { try $0.data.decode(String.self, at: "event_id") }) == Set(ids))
            #expect(try seen.allSatisfy { try $0.data.decode(Bool.self, at: "decrypted") })
        }
    }

    /// The store failure `body` threw, if it threw one.
    private static func storeFailure(_ body: () async throws -> SendResult) async -> StoreFailure? {
        do {
            _ = try await body()
            return nil
        } catch let failure as StoreFailure {
            return failure
        } catch {
            return nil
        }
    }
}

/// A `/sync` body with the room's `m.room.encryption` events removed from every state and timeline list, as a
/// server that hides the room's encryption would serve it.
enum StrippedSync {
    /// `body` without any event of type `m.room.encryption`.
    static func withoutEncryptionState(_ body: JSONValue) -> JSONValue {
        switch body {
        case .object(let object):
            return .object(JSONObject(members: object.members.map { JSONObject.Member(key: $0.key, value: withoutEncryptionState($0.value)) }))
        case .array(let items):
            return .array(items.filter { !isEncryptionEvent($0) }.map(withoutEncryptionState))
        case .null, .bool, .number, .string:
            return body
        }
    }

    /// Whether `value` is an `m.room.encryption` event.
    private static func isEncryptionEvent(_ value: JSONValue) -> Bool {
        guard case .object(let object) = value, case .string(let type) = object["type"] ?? .null else {
            return false
        }
        return type == "m.room.encryption"
    }
}
