import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What a message this Mac cannot decrypt says, through the app as it ships against real tuwunel: Bob's nio device
/// encrypts with vodozemac's Megolm for the devices Alice had then (her phone, another nio client), so a Mac she signs
/// in on afterwards holds no key for it and nothing Fabric wrote decided that.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UndecryptableMessagesCapabilityTests {
    /// A message sent before Alice signed in on this Mac says so in a few words ("Unable to decrypt · Sent before this
    /// Mac"), and the line under it, the newest such message, names the one remedy her account has: her phone holds her
    /// identity and she has no key storage, so it says to verify this Mac and never names a recovery key; its Verify This
    /// Mac… link opens the Verify This Mac sheet over the window, where she chooses how, as the banner's Verify… does
    /// (A150); its VoiceOver label says the same and its first action is Encryption Settings….
    @Test func aMessageFromBeforeThisMacSaysWhyAndLeadsToTheRemedy() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let phone = try await peers.anotherDevice(of: alice)
            try await phone.publishIdentity()
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            try await phone.sync()
            try await bob.sync()
            let before = try await bob.sendText("Before the Mac", to: room)
            let atPhone = try await phone.received(in: room).filter { $0.event == before }

            // Act
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("the old message drawn as unreadable") {
                if case .undecryptable = (try? app.shownItem(before))?.content { true } else { false }
            }
            let row = try #require(try app.shownItem(before))
            if case .undecryptable(_, let reason) = row.content, reason != .sentBeforeThisDevice {
                Issue.record("the row's reason is \(reason)")
            }
            let view = try app.rowView(of: before, in: .conversation)
            view.layoutSubtreeIfNeeded()
            let label = view.accessibilityLabel() ?? ""
            let actions = app.offeredActions(on: before)
            let link = try #require(view.inlineActionControl)
            let window = try app.window
            await app.act { link.performClick(nil) }
            try await app.settle("Verify This Mac open") {
                if let form = window.form, case .encryption(.verifyThisMac) = form.kind { true } else { false }
            }

            // Assert
            #expect(atPhone.map(\.decrypted) == [true])
            guard case .undecryptable(_, let reason) = row.content else {
                Issue.record("not undecryptable: \(row.content)")
                return
            }
            #expect(reason == .sentBeforeThisDevice)
            #expect(label.contains("Unable to decrypt · Sent before this Mac"))
            #expect(label.contains("Verify this Mac to read messages from before you signed in on it."))
            #expect(!label.contains("recovery key"), "the account has no key storage, so no recovery key is named")
            #expect(!label.contains("Before the Mac"))
            #expect(actions.first == TimelineRowAction.openEncryptionSettings.title)
            #expect(link.title == "Verify This Mac…")
            #expect(window.settings == nil, "the link sent her to Settings")
        }
    }
}
