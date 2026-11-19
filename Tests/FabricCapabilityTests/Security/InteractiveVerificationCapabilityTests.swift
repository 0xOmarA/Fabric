import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Interactive verification through the app as it ships, of a person with a cross-signing identity and of the user's own
/// other device (PLAN W15.2; trace row CAP-verification; EI 1.18, 1.24, C69; ES 1.8.11): the other side is a nio device
/// whose EI driver speaks the spec's SAS itself (`SpecSas`) and MACs the keys a cross-signed client MACs, the window
/// opens the incoming request's sheet, and Alice answers it there. Each test reads the effect where other clients see
/// it: the signatures tuwunel publishes, the other side's check of the Mac's MAC, and a held message reaching Bob.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InteractiveVerificationCapabilityTests {
    /// Bob reads the first message before Alice verifies him. He then resets his verified identity, so Alice's next
    /// message is held. His nio device verifies Alice's Mac by SAS, MACing his device key and his new master key: Alice
    /// compares the same numbers, Bob's MAC reaches the Mac before she confirms, and the sheet ends verified naming Bob's
    /// master key. tuwunel then lists the Mac's user-signing signature on Bob's master key (seen by Alice), the held
    /// message goes out without Send Anyway and Bob's nio decrypts it, and Bob's driver accepts the Mac's MAC over its
    /// device key and Alice's master key.
    @Test func verifyingAChangedVerifiedIdentitySignsItsMasterKeyAndReleasesTheHeldMessage() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            let signedIn = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            try await app.open(room)
            try await app.send("Before the change")
            try await app.settle("the first message placed") {
                (try? app.shownMessages().contains { $0.text == "Before the change" }) == true
            }
            let first = try #require(try app.shownMessages().first { $0.text == "Before the change" }?.event)
            let firstAtNio = try await bob.received(in: room).filter { $0.event == first }
            try await app.settle("Bob's device list arrived", untilAsync: { await app.lists(bob.device, of: bob.user) })
            try await app.recordVerifiedPeer(bob.user, account: signedIn.surface.account.key)
            let reset = try await bob.publishIdentity()
            try await app.settle("Bob's verified identity change is visible") {
                (try? app.window.timeline.model?.trust?.state.changed.map(\.user)) == [bob.user]
            }
            try await app.send("After the change")
            try await app.settle("the message held for Bob") {
                (try? app.shownEchoes().contains { $0.phase == .blocked(.trustPolicy) && !$0.heldPeople.isEmpty }) == true
            }
            let held = try #require(try app.shownEchoes().first { $0.phase == .blocked(.trustPolicy) })
            let atServerWhileHeld = try await scenario.server.history(of: room, as: bob.account).filter {
                $0.sender == alice.userID && ($0.type == "m.room.encrypted" || $0.type == "m.room.message")
            }
            let mac = try app.device
            let bobDeviceKey = try await bob.deviceKey()
            let before = try await scenario.server.publishedKeys(of: bob.user, device: bob.device, as: alice)

            // Act
            let sas = try await SpecSas.start(from: bob, to: alice.userID, device: mac)
            let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
            await app.press(.accept, on: sheet)
            try await app.settle(sheet: "the accept sent") { $0 == .negotiating }
            try await sas.sendKey()
            try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
            guard case .comparing(let comparison) = sheet.state.step else {
                Issue.record("the sheet left the comparison: \(sheet.state.step)")
                return
            }
            let bobNumbers = try await sas.numbers()
            try await sas.sendMac([("ed25519:\(bob.device.rawValue)", bobDeviceKey), ("ed25519:\(reset.master)", reset.master)])
            try await app.settleTheirMac(on: sheet)
            await app.press(.confirmSas, on: sheet)
            try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
            try await app.settle("the held message placed") {
                (try? app.shownMessages().contains { $0.text == "After the change" }) == true && (try? app.shownEchoes().isEmpty) == true
            }
            let sent = try #require(try app.shownMessages().first { $0.text == "After the change" }?.event)
            let atNio = try await bob.received(in: room).filter { $0.event == sent }
            let after = try await scenario.server.publishedKeys(of: bob.user, device: bob.device, as: alice)
            let aliceKeys = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            let aliceMaster = try #require(aliceKeys.master?.key)
            let aliceUserSigning = try #require(aliceKeys.userSigning?.key)
            let macAccepted = try await sas.theirMacAccepted(expecting: [
                ("ed25519:\(mac.rawValue)", try #require(aliceKeys.deviceKey)), ("ed25519:\(aliceMaster)", aliceMaster),
            ])

            // Assert
            #expect(firstAtNio == [NioReceived(event: first, sender: alice.userID, body: "Before the change", decrypted: true)])
            #expect(held.heldPeople.map(\.user) == [bob.user])
            #expect(held.heldPeople.map(\.verified) == [true])
            #expect(atServerWhileHeld.map(\.event) == [first])
            #expect(comparison.numbers == bobNumbers)
            guard case .finished(.verified(let subjects)) = sheet.state.step else {
                Issue.record("the sheet did not end verified: \(sheet.state.step)")
                return
            }
            #expect(subjects.user == bob.user)
            #expect(subjects.device == bob.device)
            #expect(subjects.masterKey?.base64 == reset.master)
            #expect(before.master?.key == reset.master)
            #expect(before.master?.signers[alice.userID.rawValue] == nil)
            #expect(after.master?.key == reset.master)
            #expect(after.master?.signers[alice.userID.rawValue] == ["ed25519:\(aliceUserSigning)"])
            #expect(macAccepted)
            #expect(atNio == [NioReceived(event: sent, sender: alice.userID, body: "After the change", decrypted: true)])
        }
    }

    /// Alice signs in on a new nio device beside her Mac, whose identity signs only the Mac. The new device verifies the
    /// Mac by SAS, MACing its device key: Alice compares the same numbers, the device's MAC reaches the Mac before she
    /// confirms, and the sheet ends verified naming the device. tuwunel then lists the device signed by Alice's
    /// self-signing key, which it was not before, and the device's driver accepts the Mac's MAC over the Mac's device
    /// key and Alice's master key.
    @Test func verifyingTheUsersOwnNewDeviceSignsItWithTheSelfSigningKey() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let mac = try app.device
            let phone = try await peers.anotherDevice(of: alice)
            try await app.settle("the new device listed by the app", untilAsync: { await app.lists(phone.device, of: alice.userID) })
            let phoneKey = try await phone.deviceKey()
            let before = try await scenario.server.publishedKeys(of: alice.userID, device: phone.device, as: alice)

            // Act
            let sas = try await SpecSas.start(from: phone, to: alice.userID, device: mac)
            let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
            await app.press(.accept, on: sheet)
            try await app.settle(sheet: "the accept sent") { $0 == .negotiating }
            try await sas.sendKey()
            try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
            guard case .comparing(let comparison) = sheet.state.step else {
                Issue.record("the sheet left the comparison: \(sheet.state.step)")
                return
            }
            let phoneNumbers = try await sas.numbers()
            try await sas.sendMac([("ed25519:\(phone.device.rawValue)", phoneKey)])
            try await app.settleTheirMac(on: sheet)
            await app.press(.confirmSas, on: sheet)
            try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
            let after = try await scenario.server.publishedKeys(of: alice.userID, device: phone.device, as: alice)
            let macKeys = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            let master = try #require(macKeys.master?.key)
            let macAccepted = try await sas.theirMacAccepted(expecting: [
                ("ed25519:\(mac.rawValue)", try #require(macKeys.deviceKey)), ("ed25519:\(master)", master),
            ])

            // Assert
            #expect(comparison.numbers == phoneNumbers)
            guard case .finished(.verified(let subjects)) = sheet.state.step else {
                Issue.record("the sheet did not end verified: \(sheet.state.step)")
                return
            }
            #expect(subjects.user == alice.userID)
            #expect(subjects.device == phone.device)
            #expect(before.deviceListed)
            #expect(!before.deviceSignedBySelfSigning)
            #expect(after.deviceSignedBySelfSigning)
            #expect(after.selfSigning?.key == macKeys.selfSigning?.key)
            #expect(macAccepted)
        }
    }
}
