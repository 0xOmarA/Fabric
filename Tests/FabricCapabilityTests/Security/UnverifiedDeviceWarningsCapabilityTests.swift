import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricStrings
import FabricUI
import Foundation
import Testing

/// The warnings about devices their owner has not verified and identities that changed, through the app as it ships,
/// against tuwunel and Synapse with nio peers (`end_to_end_encryption.md` lines 55 to 72; DESIGN 3.8.3, 3.11.8, 3.14.6,
/// C48): the conversation's composer names the person whose devices cannot read what Alice sends, the messages of such a
/// device are collapsed and say so to VoiceOver, the menu of what Alice sent names who cannot read it, and every warning
/// goes once its cause goes. Each device, signature and identity change happens in order: the next step starts only
/// once the app has shown the last.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnverifiedDeviceWarningsCapabilityTests {
    /// The shown conversation's trust statement as the window's timeline model holds it.
    static func trust(of app: CapabilityApp) throws -> ConversationTrust {
        try app.window.timeline.model?.trust?.state ?? .quiet
    }

    /// The words the composer's trust row shows, or nil while it shows none (hidden, or no trust band in the box).
    static func rowWords(in app: CapabilityApp) throws -> String? {
        let surface = try app.window.pane.composerSurface
        let banded = surface.fillRows.contains { if case .trust = $0 { true } else { false } }
        return banded && !surface.trustRow.isHidden ? surface.trustRow.sentence.stringValue : nil
    }

    /// Whether the composer shows no trust row: no trust band in the box and the row hidden.
    static func rowQuiet(in app: CapabilityApp) -> Bool {
        guard let surface = try? app.window.pane.composerSurface else {
            return false
        }
        return !surface.fillRows.contains { if case .trust = $0 { true } else { false } } && surface.trustRow.isHidden
    }

    /// Who cannot read `event`, read from the store as the message menu reads it.
    static func unreadable(_ event: EventId, in app: CapabilityApp) async throws -> [UnreadablePerson] {
        guard let model = try app.window.timeline.model else {
            return []
        }
        return await model.unreadable(of: event)
    }

    /// Bob's laptop signs itself; the composer says nothing. Bob signs in on a phone he never signs: the composer names
    /// him for one device, Alice's message is withheld from the phone and its menu names Bob with what to do, and the
    /// phone's message is collapsed with VoiceOver hearing why. A tablet he never signs makes it two devices, and Alice's
    /// next message names both, while her first still names one: the tablet was never meant to read it. Bob signs
    /// both: the composer goes quiet, and Alice's next message reaches the phone and names no one; her first is caught up
    /// on the phone, from the message it was refused (EI 1.18), and then names no one either.
    @Test(arguments: HomeserverKind.allCases) func devicesBobNeverSignedAreNamedAndMarkedUntilHeSignsThem(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let laptop = try await peers.person(prefix: "bob")
            try await laptop.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await laptop.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's laptop listed by the app", untilAsync: { await app.lists(laptop.device, of: laptop.user) })
            let quietAtFirst = (try Self.trust(of: app), try Self.rowWords(in: app))

            // Act
            let phone = try await peers.anotherDevice(of: laptop.account)
            try await app.settle("the composer names Bob for his phone") {
                let trust = (try? Self.trust(of: app)) ?? .quiet
                return trust.unsigned.map(\.devices) == [1] && (try? Self.rowWords(in: app))?.contains("has a device they haven't verified") == true
            }
            let onePhone = try Self.trust(of: app)
            let onePhoneWords = try Self.rowWords(in: app) ?? ""
            let onePhoneHelp = try app.window.pane.composerSurface.trustRow.sentence.toolTip
            try await app.send("Only the laptop reads this")
            try await app.settle("the first message placed") {
                (try? app.shownMessages().contains { $0.text == "Only the laptop reads this" }) == true
            }
            let first = try #require(try app.shownMessages().first { $0.text == "Only the laptop reads this" }?.event)
            let menu = try #require(try app.window.timeline.messageMenu(of: .item(.event(first))))
            try await app.settle("the first message's menu names Bob") {
                menu.items.contains { $0.title.contains("can't read this") }
            }
            let menuRows = menu.items.filter { $0.title.contains("can't read this") }.map { ($0.title, $0.subtitle) }
            let cannotReadFirst = try await Self.unreadable(first, in: app)
            try await phone.sync()
            let fromPhone = try await phone.sendText("From the unsigned phone", to: room)
            try await app.settle("the phone's message drawn") { (try? app.shownItem(fromPhone)) != nil }
            let phoneRow = try #require(try app.shownItem(fromPhone))
            let phoneView = try app.rowView(of: fromPhone, in: .conversation)
            phoneView.layoutSubtreeIfNeeded()
            let phoneLabel = phoneView.accessibilityLabel() ?? ""
            let phoneHelp = phoneView.accessibilityHelp() ?? ""
            let tablet = try await peers.anotherDevice(of: laptop.account)
            try await app.settle("the composer counts Bob's two unsigned devices") {
                let trust = (try? Self.trust(of: app)) ?? .quiet
                return trust.unsigned.map(\.devices) == [2] && (try? Self.rowWords(in: app))?.contains("has 2 devices they haven't verified") == true
            }
            let twoDevices = try Self.trust(of: app)
            try await app.send("After the tablet")
            try await app.settle("the message after the tablet placed") {
                (try? app.shownMessages().contains { $0.text == "After the tablet" }) == true
            }
            let afterTablet = try #require(try app.shownMessages().first { $0.text == "After the tablet" }?.event)
            let cannotReadAfterTablet = try await Self.unreadable(afterTablet, in: app)
            let cannotReadFirstAfterTablet = try await Self.unreadable(first, in: app)
            _ = try await laptop.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(phone.device.rawValue)])
            _ = try await laptop.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(tablet.device.rawValue)])
            try await app.settle("the composer quiet once Bob signed both") {
                (try? Self.trust(of: app)) == .quiet && Self.rowQuiet(in: app)
            }
            try await app.send("Now every device reads this")
            try await app.settle("the second message placed") {
                (try? app.shownMessages().contains { $0.text == "Now every device reads this" }) == true
            }
            let second = try #require(try app.shownMessages().first { $0.text == "Now every device reads this" }?.event)
            let cannotReadSecond = try await Self.unreadable(second, in: app)
            let phoneReads = try await phone.received(in: room).filter { $0.event == second }
            try await app.settle("the first message caught up on the phone", untilAsync: { @MainActor in
                (try? await Self.unreadable(first, in: app))?.isEmpty == true
            })
            let cannotReadFirstCaughtUp = try await Self.unreadable(first, in: app)

            // Assert
            #expect(quietAtFirst.0 == .quiet)
            #expect(quietAtFirst.1 == nil)
            #expect(onePhone.unsigned.map(\.user) == [laptop.user])
            #expect(onePhoneWords.hasSuffix("has a device they haven't verified"))
            #expect(onePhoneHelp == "Those devices can't read what you send here. Only their owners can verify them.")
            #expect(cannotReadFirst.map(\.user) == [laptop.user])
            #expect(cannotReadFirst.map(\.reason) == [.unsignedDevices(1)])
            #expect(menuRows.count == 1)
            #expect(menuRows.first?.0.contains("can't read this on a device they haven't verified") == true)
            #expect(menuRows.first?.1 == "Ask them to verify their devices. Your next messages will reach them.")
            guard case .fromUnverifiedDevice(let header) = phoneRow.content else {
                Issue.record("the phone's row is not marked: \(phoneRow.content)")
                return
            }
            #expect(header.sender == laptop.user)
            #expect(phoneLabel.contains(", hidden, unverified device"), "\(phoneLabel)")
            #expect(phoneHelp.contains("hasn't verified the device that sent this message"), "\(phoneHelp)")
            #expect(!phoneLabel.contains("From the unsigned phone"))
            #expect(twoDevices.unsigned.map(\.devices) == [2])
            #expect(cannotReadAfterTablet.map(\.reason) == [.unsignedDevices(2)])
            #expect(cannotReadFirstAfterTablet.map(\.reason) == [.unsignedDevices(1)])
            #expect(cannotReadSecond.isEmpty)
            #expect(phoneReads == [NioReceived(event: second, sender: alice.userID, body: "Now every device reads this", decrypted: true)])
            #expect(cannotReadFirstCaughtUp.isEmpty)
        }
    }

    /// Alice chooses every device for her messages in Settings › Privacy & Security (EI 1.18's fourth choice; the pane first
    /// shows the default) while Bob's phone, which he never signs, is
    /// listed: the composer, which named Bob for it, goes quiet; her message reaches the phone with no withheld notice and
    /// its menu names no one; and the phone's own message stays marked as from a device Bob has not verified.
    @Test(arguments: HomeserverKind.allCases) func withEveryDeviceTheComposerAndMenuSayNothingAndThePhoneReads(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let laptop = try await peers.person(prefix: "bob")
            try await laptop.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await laptop.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let phone = try await peers.anotherDevice(of: laptop.account)
            try await app.settle("the composer names Bob for his phone") { (try? Self.trust(of: app))?.unsigned.map(\.devices) == [1] }
            let named = try Self.trust(of: app)

            // Act
            let privacy = try await app.openPrivacyAndSecurity()
            let shownAtFirst = privacy.facts.sharingPolicy
            await app.perform(.sharingPolicy(.allDevices), on: privacy)
            try await app.settle("Settings shows every device") { privacy.facts.sharingPolicy == .allDevices }
            try await app.settle("the composer quiet under every device") { (try? Self.trust(of: app)) == .quiet && Self.rowQuiet(in: app) }
            try await app.send("Every device reads this")
            try await app.settle("the message placed") { (try? app.shownMessages().contains { $0.text == "Every device reads this" }) == true }
            let sent = try #require(try app.shownMessages().first { $0.text == "Every device reads this" }?.event)
            let cannotRead = try await Self.unreadable(sent, in: app)
            var phoneReads: [NioReceived] = []
            try await app.settle("the phone reads the message", untilAsync: { @MainActor in
                phoneReads = (try? await phone.received(in: room).filter { $0.event == sent }) ?? []
                return phoneReads.contains { $0.decrypted }
            })
            let notices = phone.withheldNotices().filter { $0.room == room }
            let fromPhone = try await phone.sendText("From the unsigned phone", to: room)
            try await app.settle("the phone's message drawn") { (try? app.shownItem(fromPhone)) != nil }
            let phoneRow = try #require(try app.shownItem(fromPhone))

            // Assert
            #expect(named.unsigned.map(\.user) == [laptop.user])
            #expect(shownAtFirst == .crossSignedOnly)
            #expect(cannotRead.isEmpty)
            #expect(phoneReads.last == NioReceived(event: sent, sender: alice.userID, body: "Every device reads this", decrypted: true))
            #expect(notices.isEmpty)
            guard case .fromUnverifiedDevice(let header) = phoneRow.content else {
                Issue.record("the phone's row is not marked: \(phoneRow.content)")
                return
            }
            #expect(header.sender == laptop.user)
        }
    }

    /// Bob resets his identity after Alice's app pinned it: before Alice sends anything the composer says Bob's identity
    /// changed and that her messages wait; her message is held and nothing reaches the server; Send Anyway on it accepts
    /// Bob's new identity, the composer goes quiet, and Bob's nio decrypts the message.
    @Test(arguments: HomeserverKind.allCases) func aChangedIdentityIsSaidBeforeAnySendAndHoldsTheMessageUntilAccepted(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            try await bob.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Before the change")
            try await app.settle("the first message placed") {
                (try? app.shownMessages().contains { $0.text == "Before the change" }) == true
            }
            let quietBefore = try Self.trust(of: app)

            // Act
            try await bob.publishIdentity()
            try await app.settle("the composer says Bob's identity changed") {
                let trust = (try? Self.trust(of: app)) ?? .quiet
                return trust.changed.map(\.user) == [bob.user] && (try? Self.rowWords(in: app))?.contains("identity changed") == true
            }
            let changed = try Self.trust(of: app)
            let words = try Self.rowWords(in: app) ?? ""
            let reviewOffered = try !app.window.pane.composerSurface.trustRow.review.isHidden
            let historyBefore = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID }
            try await app.send("After the change")
            try await app.settle("the message held for Bob") {
                (try? app.shownEchoes().contains { $0.phase == .blocked(.trustPolicy) && !$0.heldPeople.isEmpty }) == true
            }
            let held = try #require(try app.shownEchoes().first { $0.phase == .blocked(.trustPolicy) })
            let historyWhileHeld = try await scenario.server.history(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let stillSaid = try Self.trust(of: app)
            try await app.choose(.sendAnyway, onEcho: held.transaction)
            try await app.settle("the held message placed and the composer quiet") {
                (try? app.shownMessages().contains { $0.text == "After the change" }) == true && (try? Self.trust(of: app)) == .quiet
                    && Self.rowQuiet(in: app)
            }
            let sent = try #require(try app.shownMessages().first { $0.text == "After the change" }?.event)
            let atNio = try await bob.received(in: room).filter { $0.event == sent }

            // Assert
            #expect(quietBefore == .quiet)
            #expect(changed.changed.map(\.verified) == [false])
            #expect(words.contains("identity changed. Messages you send here wait until you verify them again or choose Send Anyway."))
            #expect(reviewOffered)
            #expect(historyWhileHeld.count == historyBefore.count)
            #expect(stillSaid.changed.map(\.user) == [bob.user])
            #expect(atNio == [NioReceived(event: sent, sender: alice.userID, body: "After the change", decrypted: true)])
        }
    }
}
