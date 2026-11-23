import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A verified person shown as verified through the app as it ships (DESIGN.md 3.14.5; row D3's defect 2): Bob is a nio
/// device with EI's driver, as row D3 builds its people, who publishes a cross-signing identity and verifies Alice's Mac
/// by the spec's SAS (`SpecSas`). What the window shows is read where a person and VoiceOver meet it: the direct
/// chat's profile panel, its header's badge slot, and the accessibility labels of both; and the server's side, the
/// signature tuwunel lists on Bob's master key, says the verification happened.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VerifiedPeopleCapabilityTests {
    /// Alice's details of her direct chat with Bob are open while Bob verifies her Mac by emoji. Before, the profile
    /// offers Verify Bob… and shows no seal; once the sheet ends verified (and tuwunel lists Alice's signature on Bob's
    /// master key), the open profile shows the seal, says "Verified" to VoiceOver, offers no Verify… and holds the
    /// Verified row, and the header's badge slot holds the seal labelled "Bob is verified", all without reopening
    /// anything. Bob then resets his identity: the seal leaves the profile and the header, and Verify… returns.
    @Test func aVerifiedPersonIsShownVerifiedUntilTheirIdentityChanges() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let first = try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob", encryption: .encrypted, members: [alice])
            try await scenario.server.markDirect(room, with: bob.user, for: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            try await app.open(room)
            try await app.send("Hello Bob")
            try await app.settle("the first message placed, Bob's devices listed to encrypt it") {
                (try? app.shownMessages().contains { $0.text == "Hello Bob" }) == true
            }
            let window = try app.window
            await app.act { window.openConversationDetails() }
            try await app.settle("the profile panel of Bob") { window.details.panel?.content.userID == bob.user.rawValue }
            let before = try #require(window.details.panel?.content)
            let headerBefore = window.header.content?.verifiedPerson
            let mac = try app.device
            try #require(try await bob.track(alice.userID).contains(mac))
            let bobDeviceKey = try await bob.deviceKey()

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
            try await sas.sendMac([("ed25519:\(bob.device.rawValue)", bobDeviceKey), ("ed25519:\(first.master)", first.master)])
            try await app.settleTheirMac(on: sheet)
            await app.press(.confirmSas, on: sheet)
            try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }
            try await app.settle("the open profile showing Bob verified") { window.details.panel?.content.isVerified == true }
            let verified = try #require(window.details.panel?.content)
            let body = try #require(window.details.panel?.body)
            let bodyLabel = body.accessibilityLabel()
            let bodyIsElement = body.isAccessibilityElement()
            let nameLabel = body.name.accessibilityLabel()
            let header = window.header.content?.verifiedPerson
            let sealShown = !window.header.seal.isHidden
            let sealLabel = window.header.seal.accessibilityLabel()
            let sealTip = window.header.seal.toolTip
            let published = try await scenario.server.publishedKeys(of: bob.user, device: bob.device, as: alice)
            let aliceKeys = try await scenario.server.publishedKeys(of: alice.userID, device: mac, as: alice)
            _ = try await bob.publishIdentity()
            try await app.settle("the profile no longer showing Bob verified") { window.details.panel?.content.isVerified == false }
            let changed = try #require(window.details.panel?.content)
            let headerChanged = window.header.content?.verifiedPerson
            let changedLabel = body.accessibilityLabel()

            // Assert
            #expect(comparison.numbers == bobNumbers)
            #expect(!before.isVerified)
            #expect(Self.offersVerify(before))
            #expect(!Self.showsVerifiedRow(before))
            #expect(headerBefore == nil)
            #expect(published.master?.signers[alice.userID.rawValue] == ["ed25519:\(try #require(aliceKeys.userSigning?.key))"])
            #expect(verified.isVerified)
            #expect(!Self.offersVerify(verified))
            #expect(Self.showsVerifiedRow(verified))
            #expect(bodyIsElement)
            #expect(Self.parts(of: bodyLabel).contains(L10n.detailsVerified()))
            #expect(Self.parts(of: bodyLabel).contains(bob.user.rawValue))
            #expect(Self.parts(of: nameLabel).contains(L10n.detailsVerified()))
            #expect(header != nil)
            #expect(sealShown)
            #expect(sealLabel == header.map { L10n.trustPersonVerified(name: UserText($0)) })
            #expect(sealTip == sealLabel)
            #expect(!changed.isVerified)
            #expect(!Self.parts(of: changedLabel).contains(L10n.detailsVerified()))
            #expect(Self.offersVerify(changed))
            #expect(headerChanged == nil)
        }
    }

    /// Whether `content` offers Verify… for its person.
    static func offersVerify(_ content: ProfileContent) -> Bool {
        content.cards.flatMap(\.rows).contains { row in
            if case .action(_, _, _, .verify) = row { true } else { false }
        }
    }

    /// Whether `content` holds the static Verified row.
    static func showsVerifiedRow(_ content: ProfileContent) -> Bool {
        content.cards.flatMap(\.rows).contains { row in
            if case .staticValue(.checkmarkSealFill, let title, nil) = row { title == L10n.detailsVerified() } else { false }
        }
    }

    /// The comma-separated parts of an accessibility label.
    static func parts(of label: String?) -> [String] {
        (label ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
