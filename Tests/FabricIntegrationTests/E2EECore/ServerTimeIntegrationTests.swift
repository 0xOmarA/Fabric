import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Persisted instants of the E2EE core come from the homeserver's `Date` header only (EI E9, R2-NOTIFICATIONS-15).
@Suite(.scratchDirectory)
struct ServerTimeIntegrationTests {
    /// With the proxy's `skewed-age` profile shifting every `origin_server_ts` ten years ahead and every
    /// `unsigned.age` by two hours while leaving `Date` alone, the three instants this package persists (a
    /// device list's validation, a fallback key's supersession and a channel repair) all lie within the wall
    /// clock window of the test (tuwunel shares the machine's clock), never near the shifted event times the
    /// same responses carried. Level L1 (tuwunel through the fault proxy).
    @Test(
        .reservedServerSlots(1), .timeLimit(.minutes(3)),
        .disabled(
            if: HarnessEnvironment.current.profileSweep.runs(.hostile),
            "its oracle reads every timeline item's timestamp as sent, and the hostile profile splices in items without one"))
    func serverInstantNeverDerivesFromEventTimestamps() async throws {
        try await E2EEScenario.with { scenario in
            // Arrange
            let tenYears = Duration.seconds(10 * 365 * 86_400)
            try await scenario.proxy.setProfiles([.skewedAge(age: .seconds(7_200), timestamp: tenYears, date: nil)])
            let before = ServerTimeIntegrationTests.wallClock().advanced(by: .seconds(-2))
            try await scenario.device.settle()
            let bob = try await scenario.register("bob")
            let room = try await ServerTimeIntegrationTests.roomWithMessage(scenario, from: bob)
            let undecryptable = try ServerTimeIntegrationTests.preKeyMessageWithUnknownKey(to: try await scenario.device.keys())
            try await scenario.sendToAlice(from: bob, type: "m.room.encrypted", content: undecryptable)
            let keys = KeyMaintenance(creator: scenario.device.creator)
            let tracker = DeviceTracker(creator: scenario.device.creator)

            // Act
            let application = try await scenario.device.sync()
            try await scenario.device.store.write { txn throws(StoreFailure) in
                _ = try keys.requestUpload(.replenish(.rotate), in: &txn)
                _ = try tracker.track([scenario.alice.userID], in: &txn)
            }
            try await scenario.device.settle()
            let after = ServerTimeIntegrationTests.wallClock().advanced(by: .seconds(2))

            // Assert
            let window = before...after
            let shifted = try ServerTimeIntegrationTests.eventTimestamps(in: application.body, room: room)
            #expect(!shifted.isEmpty)
            #expect(shifted.allSatisfy { $0 > after.advanced(by: .seconds(365 * 86_400)) })
            let instants = try await scenario.device.store.read { txn throws(StoreFailure) in
                try PersistedInstants(scenario: scenario.alice.userID, sender: undecryptable, in: txn)
            }
            #expect(instants.validation.map(window.contains) == true)
            #expect(instants.supersession.map(window.contains) == true)
            #expect(instants.repair.map(window.contains) == true)
            #expect(application.summary.undecryptable == 1)
        }
    }

    /// The wall clock now, in homeserver milliseconds.
    private static func wallClock() -> ServerInstant {
        ServerInstant(milliseconds: Int64(Date().timeIntervalSince1970 * 1_000))
    }

    /// Creates a room with alice in it and one message from `bob`, so the next sync carries event timestamps.
    private static func roomWithMessage(_ scenario: E2EEScenario, from bob: TestAccount) async throws -> String {
        let created = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: ["invite": [.string(scenario.alice.userID.rawValue)]]),
            as: bob
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(String.self, at: "room_id")
        try await scenario.joinAsAlice(try RoomId(room))
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": "timestamped"]),
            as: bob
        ).requiring(status: 200..<300, path: "send")
        return room
    }

    /// An Olm pre-key message to `recipient` naming a one-time key the recipient never published, from a
    /// device no list holds: Fabric cannot decrypt it and starts a channel repair.
    private static func preKeyMessageWithUnknownKey(to recipient: DeviceKeyPair) throws -> JSONValue {
        let sender = try OlmAccountSecrets.generate()
        let session = try Olm.createOutbound(
            sender, peerIdentity: recipient.curve25519, peerOneTimeKey: try Curve25519PrivateKey.generate().publicKey)
        let message = try Olm.encrypt(session, Array("{}".utf8)).message
        return [
            "algorithm": "m.olm.v1.curve25519-aes-sha2", "sender_key": .string(sender.identityKey.publicKey.base64),
            "ciphertext": [JSONKey(recipient.curve25519.base64): ["type": .number(JSONNumber(message.type.wire)), "body": .string(message.base64)]],
        ]
    }

    /// The `origin_server_ts` of every timeline event of `room` in a sync body.
    private static func eventTimestamps(in body: [UInt8], room: String) throws -> [ServerInstant] {
        let joined = try JSONDocument.parse(body).root.member("rooms").member("join")
        let events = try joined[JSONKey(room)]?.member("timeline").member("events").elements() ?? []
        return try events.map { ServerInstant(milliseconds: try $0.decode(Int64.self, at: "origin_server_ts")) }
    }
}

/// The three instants the E2EE core persists.
private struct PersistedInstants {
    /// `tracked_user.validated_at` of the own user.
    let validation: ServerInstant?
    /// `prekey.superseded_at` of the superseded fallback key.
    let supersession: ServerInstant?
    /// `olm_repair.last_repair_at` of the undecryptable message's sender.
    let repair: ServerInstant?

    /// Reads them; `sender` is the content whose `sender_key` names the repaired peer.
    init(scenario user: UserId, sender: JSONValue, in txn: borrowing ReadTransaction) throws(StoreFailure) {
        validation =
            switch try txn.lookup(user) {
            case .interned(let nid):
                switch try TrackedUserStore.user(nid, in: txn) {
                case .found(let record):
                    switch record.validation {
                    case .at(let instant): instant
                    case .never: nil
                    }
                case .confirmedAbsent: nil
                }
            case .notInterned: nil
            }
        supersession = try PreKeyStore.keys(.fallback, state: .superseded, in: txn).compactMap { key -> ServerInstant? in
            guard case .superseded(let at) = key.phase else { return nil }
            return at
        }.first
        guard case .object(let object) = sender, case .string(let text) = object["sender_key"] ?? .null,
            let peer = try? Curve25519PublicKey(base64: text)
        else {
            repair = nil
            return
        }
        switch try ChannelRepair.lastRepair(of: peer, in: txn) {
        case .found(let record): repair = record.lastRepairAt
        case .confirmedAbsent: repair = nil
        }
    }
}
