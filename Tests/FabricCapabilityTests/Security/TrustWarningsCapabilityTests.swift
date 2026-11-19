import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The warnings a changed identity raises, through the app as it ships against real tuwunel
/// (`end_to_end_encryption.md`: clients "SHOULD inform" a user of a contact's key change and "SHOULD prevent him from
/// sending an encrypted message ... without acknowledging the change"). Bob is a nio client with EI's drivers, whose
/// identity EI's driver publishes and then replaces as another client resets it; nothing Fabric wrote makes the change.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TrustWarningsCapabilityTests {
    /// Once Bob resets his identity, the message he sent before shows the warning shield and VoiceOver says "identity
    /// changed", with the sentence for help; Alice's next message is held, and Review Devices… on it opens Bob's profile, where she can verify him.
    @Test func anIdentityChangeWarnsOnHisMessagesAndHoldsHersUntilReviewed() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            let signedIn = try await app.signIn(alice)
            try await app.open(room)
            try await bob.sync()
            let earlier = try await bob.sendText("Before my reset", to: room)
            try await app.settle("Bob's message shown") {
                (try? app.shownMessages().contains { $0.event == earlier && $0.text == "Before my reset" }) == true
            }
            let before = try app.shownMessage(earlier)?.header.authenticity

            try await app.settle("the peer device list arrived", untilAsync: { await app.lists(bob.device, of: bob.user) })
            try await app.recordVerifiedPeer(bob.user, account: signedIn.surface.account.key)

            // Act
            try await bob.publishIdentity()
            try await app.settle("the verified identity change refuses the message") {
                guard let item = try? app.shownItem(earlier) else {
                    return false
                }
                if case .undecryptable(_, .invalid(.senderIdentityChanged)) = item.content {
                    return true
                }
                return false
            }
            let view = try app.rowView(of: earlier, in: .conversation)
            view.layoutSubtreeIfNeeded()
            let label = view.accessibilityLabel() ?? ""
            let help = (view.accessibilityHelp() ?? "").filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
            try await app.send("After his reset")
            try await app.settle("Alice's message held for Bob") {
                (try? app.shownEchoes().contains { $0.phase == .blocked(.trustPolicy) }) == true
            }
            let held = try #require(try app.shownEchoes().first { $0.phase == .blocked(.trustPolicy) })
            let heldRow = try #require(try app.window.timeline.displayed.first { item in
                if case .outgoing(let echo) = item.content { echo.transaction == held.transaction } else { false }
            })
            let heldWords = (TimelineRowDescription.failureLineLabel(of: heldRow) ?? "").filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
            let atTuwunel = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID }
            try await app.choose(.reviewDevices, onEcho: held.transaction)
            let window = try app.window
            try await app.settle("Bob's profile open") { window.details.panel?.content.userID == bob.user.rawValue }

            // Assert
            #expect(before == .decrypted(.crossSignedUnverifiedUser))
            #expect(!label.contains("Before my reset"))
            #expect(label.contains("Verified identity changed"))
            #expect(help == "You verified this person's identity before it changed. Verify them again to read their messages.")
            #expect(held.heldPeople.map(\.user) == [bob.user])
            #expect(heldWords.contains("identity changed, so Fabric paused this message"), "\(heldWords)")
            #expect(!heldWords.contains("new device"))
            #expect(atTuwunel.filter { $0.type == "m.room.encrypted" || $0.type == "m.room.message" }.isEmpty)
        }
    }
}

extension CapabilityApp {
    /// Records a completed verification so the test can exercise the peer's subsequent identity change.
    func recordVerifiedPeer(_ peer: UserId, account: AccountKey) async throws {
        let process = try #require(composition.process)
        let owner = try #require(await process.runtime.coordinator.runtime(of: account))
        let context = process.environment.attention.context(receivedAt: time.timeSource.continuousNow)
        let stored = try await owner.writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) -> PinUpdate in
            guard case .interned(let nid) = try txn.lookup(peer),
                case .found(let pin) = try IdentityPins.pin(of: nid, in: txn)
            else {
                return .refused
            }
            return try IdentityPins.adoptVerified(peer, master: pin.masterKey, in: &txn)
        }
        try #require(stored.value == .written)
    }
}
