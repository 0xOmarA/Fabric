import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who gets a room key when another device asks this Mac for it (EI 1.22; `30-e2ee-and-identity.md` "answers: forward
/// only to own verified devices"), through the app as it ships against tuwunel and Synapse, read on the wire: each
/// asking device is a real nio client with EI's drivers, and what it is sent is what its own Olm decrypted (a payload
/// only the device it was encrypted for can open) or received in the clear. A device of the user that the Mac verified
/// gets the key; a device of the user nobody verified gets none and is told `m.unauthorised`, which is true; another
/// person's device gets nothing at all.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct KeyRequestAnswerCapabilityTests {
    /// Alice's Mac sends into a room with Bob while her two other devices are unverified, so neither is sent the room
    /// key. The Mac then verifies one of them by SAS. Her verified device, her unverified device and Bob's device each
    /// ask the Mac for that session: only the verified device receives `m.forwarded_room_key` for it, from Alice, over
    /// Olm, starting at index 0; the unverified device receives no key and one `m.room_key.withheld` with
    /// `m.unauthorised` for the session; Bob's device receives neither a key nor a notice from Alice. The notices are
    /// those the requests brought: the send itself told every device it kept the key from `m.unverified`, which is true.
    /// Verifying the device also catches it up on the session it was refused (EI 1.18): it is sent the `m.room_key`
    /// itself from index 0, at most after an `m.no_olm` that says the key follows, whether before or after it asks.
    @Test(arguments: HomeserverKind.allCases) func onlyAVerifiedOwnDeviceIsSentTheKeyItAsksFor(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let bob = try await peers.person(prefix: "bob")
            let room = try await bob.createRoom(named: "Ledger", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let privacy = try await app.openPrivacyAndSecurity()
            await app.perform(.sharingPolicy(.crossSignedOnly), on: privacy)
            try await app.settle("strict sharing selected") { privacy.facts.sharingPolicy == .crossSignedOnly }
            let mac = try app.device
            let verified = try await peers.anotherDevice(of: alice)
            let unverified = try await peers.anotherDevice(of: alice)
            for device in [verified, unverified, bob] {
                try await KeyRequests.watch(device)
            }
            for device in [verified, unverified] {
                try await app.settle("Alice's other device listed by the app", untilAsync: { await app.lists(device.device, of: alice.userID) })
            }
            try await app.open(room)
            try await app.send("The ledger balances")
            try await app.settle("the message placed") { (try? app.shownMessages().contains { $0.text == "The ledger balances" }) == true }
            let sent = try #require(try app.shownMessages().first { $0.text == "The ledger balances" }?.event)
            let session = try await KeyRequests.session(of: sent, in: room, as: alice, on: scenario.server)
            try await KeyRequests.verify(verified, by: app, of: alice, mac: mac)
            let sharedBefore = try await KeyRequests.keys(sentTo: [unverified, bob], session: session, from: alice.userID)
            let noticesBefore = [verified, unverified, bob].map { $0.withheldNotices().filter { $0.sender == alice.userID }.count }

            // Act
            for device in [verified, unverified, bob] {
                try await KeyRequests.ask(device, for: session, in: room, of: alice.userID, device: mac)
            }
            try await app.settle("the requests answered") { true }
            let toVerified = try await KeyRequests.received(by: verified, session: session, from: alice.userID)
            let toUnverified = try await KeyRequests.received(by: unverified, session: session, from: alice.userID)
            let toBob = try await KeyRequests.received(by: bob, session: session, from: alice.userID)
            let noticesToVerified = verified.withheldNotices().filter { $0.sender == alice.userID }.dropFirst(noticesBefore[0])
            let noticesToUnverified = unverified.withheldNotices().filter { $0.sender == alice.userID }.dropFirst(noticesBefore[1])
            let noticesToBob = bob.withheldNotices().filter { $0.sender == alice.userID }.dropFirst(noticesBefore[2])

            // Assert
            #expect(sharedBefore.isEmpty, "a device had the key before it asked: \(sharedBefore)")
            #expect(toVerified.map(\.type).sorted() == ["m.forwarded_room_key", "m.room_key"])
            #expect(toVerified.map(\.firstIndex) == [0, 0])
            #expect(toVerified.allSatisfy { $0.room == room.rawValue })
            #expect(toUnverified.isEmpty, "\(toUnverified)")
            #expect(noticesToUnverified.map(\.code) == ["m.unauthorised"])
            #expect(noticesToUnverified.map(\.room) == [room])
            #expect(noticesToVerified.allSatisfy { $0.code == "m.no_olm" }, "\(noticesToVerified)")
            #expect(toBob.isEmpty, "\(toBob)")
            #expect(noticesToBob.isEmpty, "\(noticesToBob)")
        }
    }

    /// Bob's device sends two messages under a session it shares with nobody, then sends the Mac that session's key at
    /// index 2, so the Mac can read only the third message. Alice's verified device asks the Mac for the session: the
    /// forwarded key it is sent starts at index 2, the Mac's own first index, and opens nothing earlier.
    @Test(arguments: HomeserverKind.allCases) func aKeyThisMacHoldsFromALaterIndexIsForwardedFromThatIndex(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let bob = try await peers.person(prefix: "bob")
            let room = try await bob.createRoom(named: "Ledger", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device
            let phone = try await peers.anotherDevice(of: alice)
            try await KeyRequests.watch(phone)
            try await app.settle("Alice's phone listed by the app", untilAsync: { await app.lists(phone.device, of: alice.userID) })
            try await KeyRequests.verify(phone, by: app, of: alice, mac: mac)
            try await app.open(room)
            try await bob.sync()
            let held = try await bob.nio.peer.send("ext_ei_hold_key", ["room": .string(room.rawValue)])
            let session = try SecurityDecoding.decoded("the held session") { () throws(JSONDecodingError) in try held.decode(String.self, at: "session_id") }
            let early = [try await bob.sendText("First, closed to the Mac", to: room), try await bob.sendText("Second, closed to the Mac", to: room)]
            let released = try await bob.nio.peer.send(
                "ext_ei_keyreq_send_current_key",
                ["room": .string(room.rawValue), "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])
            let releasedAt = try SecurityDecoding.decoded("the released index") { () throws(JSONDecodingError) in try released.decode(Int.self, at: "index") }
            let late = try await bob.sendText("Third, open to the Mac", to: room)
            try await app.settle("the third message readable") { (try? app.shownMessages().contains { $0.event == late }) == true }

            // Act
            try await KeyRequests.ask(phone, for: session, in: room, of: alice.userID, device: mac)
            try await app.settle("the request answered") { true }
            let toPhone = try await KeyRequests.received(by: phone, session: session, from: alice.userID)

            // Assert
            #expect(releasedAt == 2)
            #expect(try app.shownMessages().filter { early.contains($0.event) }.isEmpty)
            #expect(toPhone.map(\.type) == ["m.forwarded_room_key"])
            #expect(toPhone.first?.firstIndex == 2)
        }
    }
}

/// One Olm payload a device decrypted.
struct ReceivedKey: Sendable, Equatable {
    /// Its type.
    let type: String
    /// The room it names.
    let room: String?
    /// The first message index of its key.
    let firstIndex: Int?
}

/// The key-request steps of these tests, over EI's drivers (`Tests/Peers/EI/ext_ei_keyreq.py`).
@MainActor
enum KeyRequests {
    /// Starts recording what `device` decrypts.
    static func watch(_ device: SecurityPeer) async throws {
        _ = try await device.nio.peer.send("ext_ei_keyreq_watch")
    }

    /// `device` asks `target` of `user` for `session` of `room`.
    static func ask(_ device: SecurityPeer, for session: String, in room: RoomId, of user: UserId, device target: DeviceId) async throws {
        _ = try await device.nio.peer.send(
            "ext_ei_keyreq_ask",
            [
                "user_id": .string(user.rawValue), "device_id": .string(target.rawValue), "room": .string(room.rawValue),
                "session_id": .string(session),
            ])
    }

    /// Syncs `device` and returns the room keys for `session` it decrypted from `sender`.
    static func received(by device: SecurityPeer, session: String, from sender: UserId) async throws -> [ReceivedKey] {
        try await device.sync()
        let answer = try await device.nio.peer.send("ext_ei_keyreq_received")
        return try SecurityDecoding.decoded("the received payloads") { () throws(JSONDecodingError) in
            var keys: [ReceivedKey] = []
            for item in try answer.member("received").elements() {
                guard try item.decodeIfPresent(String.self, at: "session_id") == session,
                    try item.decode(String.self, at: "sender") == sender.rawValue
                else {
                    continue
                }
                keys.append(
                    ReceivedKey(
                        type: try item.decode(String.self, at: "type"), room: try item.decodeIfPresent(String.self, at: "room_id"),
                        firstIndex: try item.decodeIfPresent(Int.self, at: "first_index")))
            }
            return keys
        }
    }

    /// The room keys for `session` each of `devices` decrypted from `sender` so far.
    static func keys(sentTo devices: [SecurityPeer], session: String, from sender: UserId) async throws -> [ReceivedKey] {
        var all: [ReceivedKey] = []
        for device in devices {
            all += try await received(by: device, session: session, from: sender)
        }
        return all
    }

    /// The Megolm session of `event` as the server holds it.
    static func session(of event: EventId, in room: RoomId, as reader: TestAccount, on server: CapabilityServer) async throws -> String {
        let path = "/_matrix/client/v3/rooms/\(SecurityDecoding.escaped(room.rawValue))/event/\(SecurityDecoding.escaped(event.rawValue))"
        let response = try await server.tenant.request(RawAdminRequest(method: .get, path: path), as: reader).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try SecurityDecoding.decoded("the event's session") { () throws(JSONDecodingError) in
            try root.member("content").decode(String.self, at: "session_id")
        }
    }

    /// The Mac verifies `device` of `account` by SAS, as Alice comparing the numbers would, until the sheet ends verified.
    static func verify(_ device: SecurityPeer, by app: CapabilityApp, of account: TestAccount, mac: DeviceId) async throws {
        let key = try await device.deviceKey()
        let sas = try await SpecSas.start(from: device, to: account.userID, device: mac)
        let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
        await app.press(.accept, on: sheet)
        try await app.settle(sheet: "the accept sent") { $0 == .negotiating }
        try await sas.sendKey()
        try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
        _ = try await sas.numbers()
        try await sas.sendMac([("ed25519:\(device.device.rawValue)", key)])
        try await app.settleTheirMac(on: sheet)
        await app.press(.confirmSas, on: sheet)
        try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
        guard case .finished(.verified(_)) = sheet.state.step else {
            throw HarnessFailure.malformed(what: "verifying \(device.device.rawValue)", reason: "\(sheet.state.step)")
        }
        try await app.settle("the signature applied") { true }
    }
}
