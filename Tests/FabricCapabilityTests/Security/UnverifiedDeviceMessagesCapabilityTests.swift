import AppKit
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The app displays and notifies on messages from both devices. Independent clients send both messages,
/// with a cross-signature on one device only.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnverifiedDeviceMessagesCapabilityTests {
    /// Both bodies show. The unsigned phone's message carries its authenticity mark.
    @Test func signedAndUnsignedDevicesMessagesShowAndNotify() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let laptop = try await peers.person(prefix: "bob")
            try await laptop.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await laptop.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let phone = try await peers.anotherDevice(of: laptop.account)
            try await app.settle("Bob's phone listed by the app", untilAsync: { await app.lists(phone.device, of: phone.user) })
            try await laptop.sync()
            try await phone.sync()

            // Act
            let fromLaptop = try await laptop.sendText("From the laptop", to: room)
            let fromPhone = try await phone.sendText("From the phone", to: room)
            try await app.settle("both notifications") { (try? app.deliveredNotifications().count) == 2 }
            let notified = try app.deliveredNotifications().map(\.content.body)
            try await app.open(room)
            try await app.settle("both rows drawn") { (try? app.shownItem(fromLaptop)) != nil && (try? app.shownItem(fromPhone)) != nil }
            let laptopRow = try app.shownItem(fromLaptop)?.content
            let phoneRow = try #require(try app.shownItem(fromPhone))
            let view = try app.rowView(of: fromPhone, in: .conversation)
            view.layoutSubtreeIfNeeded()
            let label = view.accessibilityLabel() ?? ""
            let atTuwunel = try await scenario.server.history(of: room, as: laptop.account).filter { [fromLaptop, fromPhone].contains($0.event) }

            // Assert
            #expect(atTuwunel.map(\.type) == ["m.room.encrypted", "m.room.encrypted"])
            #expect(notified.contains { $0.contains("From the laptop") })
            #expect(notified.contains { $0.contains("From the phone") })

            if case .message(let message) = laptopRow {
                #expect(VisibleText.of(message.document) == "From the laptop")
            } else {
                Issue.record("the laptop's row is not a message: \(String(describing: laptopRow))")
            }
            guard case .message(let message) = phoneRow.content else {
                Issue.record("expected the unsigned phone's complete message")
                return
            }
            #expect(message.header.sender == phone.user)
            #expect(message.header.authenticity == .decrypted(.notCrossSigned))
            #expect(VisibleText.of(message.document) == "From the phone")
            #expect(label.contains("From the phone"))
            #expect(view.inlineActionControl == nil)
        }
    }
}
