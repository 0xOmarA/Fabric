import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Encrypted rooms when the other side's devices or identity change, through the app as it ships (PLAN W15.2; trace
/// rows CAP-send and CAP-verification; EI 1.18, C64, C69; DESIGN 3.12.2): the account's sharing policy (only devices
/// their owner cross-signed receive keys) decides which of Bob's nio devices can read what Alice types, and a changed
/// identity holds her message until she chooses Send Anyway on its row.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EncryptedRoomDevicesCapabilityTests {
    /// Bob cross-signs his laptop and adds a phone he has not signed: Alice's message reaches the laptop, and the phone
    /// gets tuwunel's copy it cannot decrypt with Fabric's `m.unverified` withheld notice for the room; once Bob signs
    /// the phone, Alice's next message reaches it too.
    @Test(arguments: HomeserverKind.allCases) func verificationOfANewDeviceInAnEncryptedRoomGivesItKeysOnlyOnceItsOwnerSignsIt(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let laptop = try await peers.person(prefix: "bob")
            try await laptop.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await laptop.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let privacy = try await app.openPrivacyAndSecurity()
            await app.perform(.sharingPolicy(.crossSignedOnly), on: privacy)
            try await app.settle("strict sharing selected") { privacy.facts.sharingPolicy == .crossSignedOnly }
            let phone = try await peers.anotherDevice(of: laptop.account)
            try await app.settle("Bob's phone listed by the app", untilAsync: { await app.lists(phone.device, of: phone.user) })

            // Act
            try await app.send("Only the laptop reads this")
            try await app.settle("the first message placed") {
                (try? app.shownMessages().contains { $0.text == "Only the laptop reads this" }) == true
            }
            let first = try #require(try app.shownMessages().first { $0.text == "Only the laptop reads this" }?.event)
            let laptopFirst = try await laptop.received(in: room).filter { $0.event == first }
            let phoneFirst = try await phone.received(in: room).filter { $0.event == first }
            let withheld = phone.withheldNotices().filter { $0.room == room }
            _ = try await laptop.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(phone.device.rawValue)])
            try await app.settle("Bob's signature of the phone read by the app") { true }
            try await app.send("Now the phone reads this too")
            try await app.settle("the second message placed") {
                (try? app.shownMessages().contains { $0.text == "Now the phone reads this too" }) == true
            }
            let second = try #require(try app.shownMessages().first { $0.text == "Now the phone reads this too" }?.event)
            let phoneSecond = try await phone.received(in: room).filter { $0.event == second }
            let atTuwunel = try await scenario.server.history(of: room, as: laptop.account).filter { $0.sender == alice.userID }

            // Assert
            #expect(laptopFirst == [NioReceived(event: first, sender: alice.userID, body: "Only the laptop reads this", decrypted: true)])
            #expect(phoneFirst == [NioReceived(event: first, sender: alice.userID, body: nil, decrypted: false)])
            #expect(withheld.map(\.code) == ["m.unverified"])
            #expect(withheld.map(\.sender) == [alice.userID])
            #expect(phoneSecond == [NioReceived(event: second, sender: alice.userID, body: "Now the phone reads this too", decrypted: true)])
            #expect(atTuwunel.filter { [first, second].contains($0.event) }.map(\.type) == ["m.room.encrypted", "m.room.encrypted"])
        }
    }

    /// Bob resets his identity after Alice's app pinned it: Alice's next message is held, its row naming Bob, and
    /// tuwunel holds nothing new from her; Send Anyway on the row accepts Bob's new identity, the message goes out, and
    /// Bob's nio decrypts it.
    @Test func sendInAnEncryptedRoomAfterAnIdentityChangeIsHeldUntilSendAnyway() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            let signedIn = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Before the change")
            try await app.settle("the first message placed") {
                (try? app.shownMessages().contains { $0.text == "Before the change" }) == true
            }
            try await app.settle("the peer device list arrived", untilAsync: { await app.lists(bob.device, of: bob.user) })
            try await app.recordVerifiedPeer(bob.user, account: signedIn.surface.account.key)
            try await bob.publishIdentity()
            try await app.settle("Bob's verified identity change is visible") {
                (try? app.window.timeline.model?.trust?.state.changed.map(\.user)) == [bob.user]
            }

            // Act
            try await app.send("After the change")
            try await app.settle("the message held for Bob") {
                (try? app.shownEchoes().contains { $0.phase == .blocked(.trustPolicy) && !$0.heldPeople.isEmpty }) == true
            }
            let held = try #require(try app.shownEchoes().first { $0.phase == .blocked(.trustPolicy) })
            let atTuwunelWhileHeld = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID }
            try await app.choose(.sendAnyway, onEcho: held.transaction)
            try await app.settle("the held message placed") {
                (try? app.shownMessages().contains { $0.text == "After the change" }) == true && (try? app.shownEchoes().isEmpty) == true
            }
            let sent = try #require(try app.shownMessages().first { $0.text == "After the change" }?.event)
            let atNio = try await bob.received(in: room).filter { $0.event == sent }
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID }

            // Assert
            #expect(held.heldPeople.map(\.user) == [bob.user])
            #expect(held.heldPeople.map(\.verified) == [true])
            #expect(atTuwunelWhileHeld.filter { $0.type == "m.room.encrypted" }.count == 1)
            #expect(atNio == [NioReceived(event: sent, sender: alice.userID, body: "After the change", decrypted: true)])
            #expect(atTuwunel.filter { $0.type == "m.room.encrypted" }.count == 2)
            #expect(atTuwunel.last?.event == sent)
        }
    }
}
