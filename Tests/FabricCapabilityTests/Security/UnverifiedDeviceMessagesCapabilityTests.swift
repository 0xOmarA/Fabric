import AppKit
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Messages from a device its sender has not cross-signed, through the app as it ships against real tuwunel
/// (`end_to_end_encryption.md` lines 68 to 71: such messages "cannot be trusted and SHOULD NOT be displayed to the user").
/// Bob publishes a cross-signing identity from his laptop, which signs the laptop, then adds a phone he never signs; both
/// are nio clients with EI's drivers (`SecurityPeers`), which encrypt with vodozemac's Megolm and say nothing of Fabric's
/// trust reading, so the only thing telling the two apart is Fabric reading Bob's published signatures.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnverifiedDeviceMessagesCapabilityTests {
    /// The laptop's message shows as text and notifies with its words; the phone's notifies without them, collapses to a
    /// line naming Bob with Show Message, and VoiceOver hears neither its words nor anything but that line and the
    /// action. Show Message shows the phone's words in the row.
    @Test func aMessageFromAnUnsignedDeviceIsCollapsedUntilShownAndOneFromASignedDeviceShows() async throws {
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
            let collapsedView = try app.rowView(of: fromPhone, in: .conversation)
            collapsedView.layoutSubtreeIfNeeded()
            let collapsedLabel = collapsedView.accessibilityLabel() ?? ""
            let collapsedActions = app.offeredActions(on: fromPhone)
            let showMessage = try #require(collapsedView.inlineActionControl)
            let atTuwunel = try await scenario.server.history(of: room, as: laptop.account).filter { [fromLaptop, fromPhone].contains($0.event) }
            await app.act { showMessage.performClick(nil) }
            try await app.settle("the phone's message shown") {
                (try? app.shownMessages().contains { $0.event == fromPhone && $0.text == "From the phone" }) == true
            }

            // Assert
            #expect(atTuwunel.map(\.type) == ["m.room.encrypted", "m.room.encrypted"])
            #expect(notified.contains { $0.contains("From the laptop") })
            #expect(!notified.contains { $0.contains("From the phone") })
            #expect(notified.contains { $0.contains("sent a message from an unverified device") })
            if case .message(let message) = laptopRow {
                #expect(VisibleText.of(message.document) == "From the laptop")
            } else {
                Issue.record("the laptop's row is not a message: \(String(describing: laptopRow))")
            }
            guard case .fromUnverifiedDevice(let header) = phoneRow.content else {
                Issue.record("the phone's row is not collapsed: \(phoneRow.content)")
                return
            }
            #expect(header.sender == phone.user)
            #expect(!collapsedLabel.contains("From the phone"))
            #expect(collapsedLabel.contains("sent from a device"))
            #expect(collapsedActions.first == TimelineRowAction.showMessage.title)
            #expect(!collapsedActions.contains(TimelineRowAction.copy.title))
            #expect(!collapsedActions.contains(TimelineRowAction.reply.title))
        }
    }
}
