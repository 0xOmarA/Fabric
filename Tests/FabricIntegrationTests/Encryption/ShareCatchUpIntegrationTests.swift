import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The fourth sharing choice and the catch-up of refused devices (EI 1.18) against tuwunel and nio. Bob publishes a
/// cross-signing identity with the EI trust extension and signs his laptop, not his phone; alice's device shares under
/// the choice stored on it (`StoredSharingPolicy`), and an answered device query wakes the late shares as the account
/// runtime's does (the test device registers `DeferredShareWake`). Under the explicit strict choice the phone is refused every message; the cases change what may let it in.
@Suite(.scratchDirectory)
struct ShareCatchUpIntegrationTests {
    /// With every device chosen, bob's unsigned phone decrypts the message and receives no withheld notice.
    @Test
    func withEveryDeviceTheUnsignedPhoneReadsTheMessageAndGetsNoNotice() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            let people = try await Self.people(in: scenario)
            try await Self.choose(.allDevices, in: scenario)
            let device = scenario.device

            // Act
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("for every device"), to: people.room).sent()
            }
            let read = try await Self.read([sent], at: people.phone, in: people.room)
            let notices = Self.notices(at: people.phone)

            // Assert
            await people.stop()
            #expect(sent.outcome == .allDevices)
            #expect(read == [Read(decrypted: true, body: "for every device")])
            #expect(notices.isEmpty)
        }
    }

    /// Three messages go under the strict choice, the room's key replaced after the second, so the phone was refused two
    /// sessions; then alice chooses every device. The next syncs catch the phone up: one `m.room_key` per session, each
    /// from the first message it was refused, and nio decrypts all three messages.
    @Test
    func wideningTheChoiceAfterThreeMessagesMakesAllThreeReadable() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            try await Self.choose(.crossSignedOnly, in: scenario)
            let people = try await Self.people(in: scenario)
            let device = scenario.device

            let outcome = try await device.withEngine { engine in
                let sent = try await Self.sendThree(in: people.room, scenario: scenario, engine: engine)
                let before = try await Self.read(sent, at: people.phone, in: people.room)

                // Act
                try await Self.choose(.allDevices, in: scenario)
                try await Self.catchUp(scenario)
                return CatchUpOutcome(
                    sent: sent, before: before, after: try await Self.read(sent, at: people.phone, in: people.room),
                    keys: Self.roomKeys(at: people.phone))
            }

            // Assert
            await people.stop()
            #expect(outcome.sent.allSatisfy { $0.outcome == .withheldFrom([WithheldDevice(user: people.bob, target: .device(people.phoneDevice), code: .unverified)]) })
            #expect(outcome.before.allSatisfy { !$0.decrypted })
            #expect(outcome.after == Self.three.map { Read(decrypted: true, body: $0) })
            #expect(outcome.keys == Self.oncePerSession(outcome.sent))
        }
    }

    /// The same three messages, and alice keeps the default; bob then signs his phone. The next query of his devices
    /// (his list changed in alice's sync) marks him, and the next syncs give the phone both sessions from the first
    /// message it was refused: nio decrypts all three.
    @Test
    func signingThePhoneAfterThreeMessagesMakesAllThreeReadable() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            try await Self.choose(.crossSignedOnly, in: scenario)
            let people = try await Self.people(in: scenario)
            let device = scenario.device

            let outcome = try await device.withEngine { engine in
                let sent = try await Self.sendThree(in: people.room, scenario: scenario, engine: engine)
                let before = try await Self.read(sent, at: people.phone, in: people.room)

                // Act
                _ = try await people.laptop.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(people.phoneDevice.rawValue)])
                try await Self.catchUp(scenario)
                return CatchUpOutcome(
                    sent: sent, before: before, after: try await Self.read(sent, at: people.phone, in: people.room),
                    keys: Self.roomKeys(at: people.phone))
            }

            // Assert
            await people.stop()
            #expect(outcome.before.allSatisfy { !$0.decrypted })
            #expect(outcome.after == Self.three.map { Read(decrypted: true, body: $0) })
            #expect(outcome.keys == Self.oncePerSession(outcome.sent))
        }
    }

    /// The same three messages; bob then leaves the room, and alice chooses every device. The phone qualifies by the
    /// choice but is no longer in the room: it gets no key of either session, its shares stay withheld, and nio decrypts
    /// none of the three.
    @Test
    func aDeviceWhoseOwnerLeftTheRoomGetsNothing() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            try await Self.choose(.crossSignedOnly, in: scenario)
            let people = try await Self.people(in: scenario)
            let device = scenario.device

            let outcome = try await device.withEngine { engine in
                let sent = try await Self.sendThree(in: people.room, scenario: scenario, engine: engine)
                try await people.laptop.leave(people.room)
                try await device.sync()
                try await scenario.settle()

                // Act
                try await Self.choose(.allDevices, in: scenario)
                try await Self.catchUp(scenario)
                try await people.phone.syncOnce()
                var shares: [Int64] = []
                for session in Set(sent.map(\.encrypted.session.sessionId)) {
                    let states = try await EncryptionInspection.shares(of: OutboundSessionRef(sessionId: session), in: device.store)
                    shares.append(states[people.phoneDevice.rawValue] ?? 0)
                }
                return LeftOutcome(sent: sent, keys: Self.roomKeys(at: people.phone), shares: shares)
            }

            // Assert
            await people.stop()
            #expect(outcome.sent.count == 3)
            #expect(outcome.keys.isEmpty)
            #expect(outcome.shares == [4, 4])
        }
    }

    /// Bob leaves after a message his phone was refused, alice sends one while he is out, he rejoins, and alice then
    /// chooses every device: the phone is caught up on the message sent while he was in the room and refused (the session
    /// replaced at his leave keeps it), and never on the one sent while he was out.
    @Test
    func aMemberWhoLeftAndRejoinedIsCaughtUpOnWhatTheyWereRefusedWhileInAndNothingSentWhileOut() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            try await Self.choose(.crossSignedOnly, in: scenario)
            let people = try await Self.people(in: scenario)
            let device = scenario.device

            let reads = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                let whileIn = try await driver.send(try .text("while bob is in"), to: people.room).sent()
                try await people.laptop.leave(people.room)
                try await device.sync()
                try await scenario.settle()
                let whileOut = try await driver.send(try .text("while bob is out"), to: people.room).sent()
                let path = "/_matrix/client/v3/rooms/\(people.room.rawValue)/invite"
                _ = try await scenario.server.request(
                    RawAdminRequest(method: .post, path: path, body: ["user_id": .string(people.bob.rawValue)]), as: scenario.alice
                ).requiring(status: 200..<300, path: path)
                try await people.laptop.syncOnce()
                try await people.laptop.join(people.room)
                try await people.phone.syncOnce()
                try await device.sync()
                try await scenario.settle()

                // Act
                try await Self.choose(.allDevices, in: scenario)
                try await Self.catchUp(scenario)
                return try await Self.read([whileIn, whileOut], at: people.phone, in: people.room)
            }

            // Assert
            await people.stop()
            #expect(reads == [Read(decrypted: true, body: "while bob is in"), Read(decrypted: false, body: nil)])
        }
    }

    /// Bob's phone first sends a message, so alice's device already has an encrypted channel to it and nothing about a
    /// channel opening wakes a late share later. Two messages go under the strict choice, refusing bob's phone and carol's
    /// identityless laptop; carol then leaves, which
    /// marks the room's key for replacement without replacing it; alice chooses every device while the key is only
    /// marked, and the next send replaces it. The phone then reads both messages from the replaced key and the third from
    /// the new one, while carol, who left, is never shared a key (her refused shares stay withheld): a device's catch-up is done only once every session that
    /// refused it was shared to it or owes it nothing, a session marked for replacement once it is a kept replaced one.
    @Test
    func aDeviceThatQualifiesWhileTheKeyIsMarkedForReplacementIsCaughtUpOnceItIsReplaced() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            try await Self.choose(.crossSignedOnly, in: scenario)
            let people = try await Self.people(in: scenario)
            let carol = try await scenario.register("carol")
            let carolsNio = try await scenario.nio(carol)
            try await people.laptop.invite(carol.userID, to: people.room)
            try await carolsNio.syncOnce()
            try await carolsNio.join(people.room)
            try await carolsNio.syncOnce()
            try await people.phone.syncOnce()
            _ = try await people.phone.sendText("from the phone", to: people.room)
            let device = scenario.device
            try await device.sync()
            try await device.settle()

            let outcome = try await device.withEngine { engine in
                let driver = SendDriver(device: device, engine: engine)
                let before = [
                    try await driver.send(try .text("one"), to: people.room).sent(), try await driver.send(try .text("two"), to: people.room).sent(),
                ]
                try await carolsNio.leave(people.room)
                try await device.sync()
                try await scenario.settle()

                // Act
                try await Self.choose(.allDevices, in: scenario)
                try await Self.catchUp(scenario)
                let after = try await driver.send(try .text("three"), to: people.room).sent()
                try await Self.catchUp(scenario)
                var carolsShares: [String] = []
                for session in Set((before + [after]).map(\.encrypted.session.sessionId)) {
                    let states = try await EncryptionInspection.shares(of: OutboundSessionRef(sessionId: session), in: device.store)
                    carolsShares += states.filter { $0.key == carol.deviceID.rawValue }.map { "\($0.value)" }
                }
                return CatchUpOutcome(
                    sent: before + [after], before: [], after: try await Self.read(before + [after], at: people.phone, in: people.room),
                    keys: carolsShares)
            }

            // Assert
            await people.stop()
            await carolsNio.stop()
            #expect(outcome.sent[1].encrypted.session == outcome.sent[0].encrypted.session)
            #expect(outcome.sent[2].encrypted.session != outcome.sent[0].encrypted.session)
            #expect(outcome.after == Self.three.map { Read(decrypted: true, body: $0) })
            #expect(outcome.keys.allSatisfy { $0 == "4" })
        }
    }

    /// The three messages' words.
    static let three = ["one", "two", "three"]

    /// Bob with his signed laptop and unsigned phone, both synced, and the room his laptop creates with alice.
    private static func people(in scenario: EncryptionScenario) async throws -> People {
        let bob = try await scenario.register("bob")
        let laptop = try await scenario.nio(bob)
        try await laptop.syncOnce()
        _ = try await laptop.peer.send("ext_ei_xsign_bootstrap", .object(JSONObject()))
        _ = try await laptop.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.deviceID.rawValue)])
        let phoneAccount = try await scenario.secondDevice(of: bob)
        let phone = try await scenario.nio(phoneAccount)
        try await phone.syncOnce()
        let room = try await scenario.encryptedRoom(createdBy: laptop)
        try await scenario.device.settle()
        return People(bob: bob.userID, laptop: laptop, phone: phone, phoneDevice: phoneAccount.deviceID, room: room)
    }

    /// Alice's device sends the three messages, its room key replaced after the second, as a restart replaces it.
    private static func sendThree(in room: RoomId, scenario: EncryptionScenario, engine: IntentEngine) async throws -> [SentEvent] {
        let driver = SendDriver(device: scenario.device, engine: engine)
        var sent: [SentEvent] = []
        for (number, text) in three.enumerated() {
            if number == 2 {
                try await RetiredSessionOwedKeyIntegrationTests.retire(room, in: scenario.device.store)
            }
            sent.append(try await driver.send(try .text(text), to: room).sent())
        }
        return sent
    }

    /// Stores `policy` as alice's choice, as the command handler does.
    private static func choose(_ policy: SharingPolicy, in scenario: EncryptionScenario) async throws {
        try await scenario.device.store.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(policy, in: &txn) }
    }

    /// Syncs alice's device and lets the engine run, three rounds: a list answered and its mark, the catch-up pass, the
    /// completions and their to-device requests.
    private static func catchUp(_ scenario: EncryptionScenario) async throws {
        for _ in 0..<3 {
            try await scenario.device.sync()
            try await scenario.settle()
        }
    }

    /// How `peer` reads each of `sent` now, from the room's history.
    private static func read(_ sent: [SentEvent], at peer: NioPeer, in room: RoomId) async throws -> [Read] {
        try await peer.syncOnce()
        let history = try await peer.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 20])
        let events = try history.member("events").elements()
        return sent.map { sent in
            let event = events.first { (try? $0.decode(String.self, at: "event_id")) == sent.event.rawValue }
            return Read(
                decrypted: (try? event?.decode(Bool.self, at: "decrypted")) ?? false, body: try? event?.decodeIfPresent(String.self, at: "body"))
        }
    }

    /// The sessions of the `m.room_key` messages `peer` received, one entry per message, sorted.
    private static func roomKeys(at peer: NioPeer) -> [String] {
        peer.peer.events(named: "to_device").compactMap { event -> String? in
            guard (try? event.data.member("source").decode(String.self, at: "type")) == "m.room_key" else {
                return nil
            }
            return try? event.data.member("source").member("content").decode(String.self, at: "session_id")
        }.sorted()
    }

    /// The withheld codes `peer` received.
    private static func notices(at peer: NioPeer) -> [String] {
        peer.peer.events(named: "to_device").compactMap { event -> String? in
            guard (try? event.data.member("source").decode(String.self, at: "type")) == "m.room_key.withheld" else {
                return nil
            }
            return try? event.data.member("source").member("content").decode(String.self, at: "code")
        }
    }

    /// One key per session of `sent`, sorted.
    private static func oncePerSession(_ sent: [SentEvent]) -> [String] {
        Set(sent.map(\.encrypted.session.sessionId.rawValue)).sorted()
    }
}

/// Bob's devices and the room.
private struct People: Sendable {
    /// Bob.
    let bob: UserId
    /// His laptop, signed.
    let laptop: NioPeer
    /// His phone, unsigned.
    let phone: NioPeer
    /// The phone's device ID.
    let phoneDevice: DeviceId
    /// The room.
    let room: RoomId

    /// Stops both peers.
    func stop() async {
        await laptop.stop()
        await phone.stop()
    }
}

/// One message as the phone reads it.
private struct Read: Sendable, Equatable {
    /// Whether nio decrypted it.
    let decrypted: Bool
    /// Its words, when read.
    let body: String?
}

/// What a catch-up case observed.
private struct CatchUpOutcome: Sendable {
    /// The three sends.
    let sent: [SentEvent]
    /// The phone's reading before the change.
    let before: [Read]
    /// The phone's reading after the catch-up.
    let after: [Read]
    /// The sessions of the room keys the phone received.
    let keys: [String]
}

/// What the left-room case observed.
private struct LeftOutcome: Sendable {
    /// The three sends.
    let sent: [SentEvent]
    /// The sessions of the room keys the phone received.
    let keys: [String]
    /// The phone's share state in each session.
    let shares: [Int64]
}
