import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Late keys, placeholders and decryption across owners (PN 1.7.6; PN-S8, PN-S9, PN-S37, PN-S53; C4): nio holds a
/// message's room key back from Fabric's device and releases it later.
@Suite(.serialized, .scratchDirectory)
struct DecryptionNotificationSystemTests {
    /// PN-S8: a DM whose key is held past the 8 s grace is shown as a placeholder (category `placeholder`, no message
    /// text) and, once the key arrives, updated in place: the same identifier added again as a silent passive message
    /// with the text. A DM whose key arrives 5 s after the message was placed is never a placeholder: one add, the
    /// message with its text.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func lateRoomKeyUpgradesPlaceholderInPlace() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            try KeyWithholding.enable(in: scenario)
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("latekey", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            let late = try await KeyWithholding.send(["late-s8"], to: room, from: bob, withholdingFrom: account)
            let placeholder = try await center.waitForAdd("the placeholder") { $0.request.category == .placeholder }

            // Act
            try await KeyWithholding.release(late, from: bob, to: account)
            let update = try await center.waitForAdd("the placeholder's update") { $0.text.contains("late-s8") }
            let quick = try await KeyWithholding.send(["quick-s8"], to: room, from: bob, withholdingFrom: account)
            try await scenario.waitForPlaced(quick.map(\.event), account: account, through: app)
            try await Task.sleep(for: .seconds(5))
            try await KeyWithholding.release(quick, from: bob, to: account)
            let quickAdds = try await center.waitForEvents(["quick-s8"])
            let lateAdds = try center.adds().filter { $0.request.identifier == placeholder.request.identifier }

            // Assert
            #expect(!placeholder.text.contains("late-s8"))
            #expect(update.request.identifier == placeholder.request.identifier)
            #expect(update.request.category == .message)
            #expect(update.request.sound == .none)
            #expect(update.request.interruption == .passive)
            #expect(lateAdds.count == 2)
            #expect(quickAdds["quick-s8"]?.count == 1)
            #expect(quickAdds["quick-s8"]?.first?.request.category == .message)
            #expect(try center.adds(of: .event).filter { $0.request.category == .placeholder }.count == 1)
        }
    }

    /// PN-S9: a DM whose key is withheld arrives while the agent owns; an app launches and owns before the key; the key
    /// then reaches the app: the message has one identifier, every add of it is silent, and the last one carries the
    /// message's text. Whether the key lands before or after the app's first deadline transaction (which treats the
    /// inherited grace as expired) only decides whether a silent placeholder precedes the silent post; a key landing
    /// while the app adds that placeholder still updates it in place (CR-W7-12).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func lateKeyAfterOwnerChangePostsSilently() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            try KeyWithholding.enable(in: scenario)
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("handkey", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            let withheld = try await KeyWithholding.send(["handover-s9"], to: room, from: bob, withholdingFrom: account)
            try await scenario.waitForPlaced(withheld.map(\.event), account: account, through: agent)

            // Act
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await KeyWithholding.release(withheld, from: bob, to: account)
            let posted = try await center.waitForEvents(["handover-s9"])
            let identifier = try #require(posted["handover-s9"]?.first?.request.identifier)
            let adds = try center.adds().filter { $0.request.identifier == identifier }

            // Assert
            #expect(posted["handover-s9"]?.identifiers.count == 1)
            #expect(adds.sounding.isEmpty)
            #expect(adds.last?.text.contains("handover-s9") == true)
            #expect(adds.last?.presenter == "app")
        }
    }

    /// PN-S37: the agent decrypts nio's first DM (an Olm session from nio's device now exists in the store); an app
    /// launches and owns; nio rotates its Megolm session, so the next DM's key comes over that Olm session, which the
    /// app decrypts from the agent's committed state without restarting: the DM is posted with its text by the app.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func newOwnerDecryptsAndNotifiesWithoutRestart() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("olmowner", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("first-s37", to: room)
            try await center.waitForEvents(["first-s37"])
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)

            // Act
            _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            let next = try await bob.sendText("next-s37", to: room)
            let posted = try await center.waitForEvents(["next-s37"])
            let states = try await app.eventStates([next], account: account.key)

            // Assert
            #expect(posted["next-s37"]?.first?.presenter == "app")
            #expect(posted["next-s37"]?.first?.request.category == .message)
            #expect(states.first?.body == "next-s37")
            #expect(!app.hasExited)
        }
    }

    /// PN-S53: nio withholds the keys of three DMs it sends while the host sleeps (no network, more than 120 s, ages
    /// skewed an hour older): at wake the DM is notified as a placeholder or in the room's summary, with no "unable to
    /// decrypt" text; the rooms the badge counts are exactly the rooms with something shown (the DM); a key arriving
    /// later updates a placeholder in place (the same identifier, the text, silent).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func overnightUndecryptableDMsAreNotifiedAtWake() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            try KeyWithholding.enable(in: scenario)
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("overnight", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("evening-s53", to: room) }
            let withheld = try await KeyWithholding.send(["dm-1-s53", "dm-2-s53", "dm-3-s53"], to: room, from: bob, withholdingFrom: account)

            // Act
            try await night.end(waking: [agent])
            try await scenario.waitForPlaced(withheld.map(\.event), account: account, through: agent)
            let shown = try await center.waitForAdd("the DM's notification at wake") { add in
                (add.kind == .event && add.request.category == .placeholder) || add.kind == .summary
            }
            let store = StoreRows(account, in: scenario)
            let badgeRooms = try store.roomsWithNotifications()
            try await KeyWithholding.release(withheld, from: bob, to: account)
            try await scenario.waitForDecrypted(withheld.map(\.event), account: account, through: agent)
            let updates = try await DecryptedUpdates.wait(after: shown, in: center)

            // Assert
            #expect(!shown.text.lowercased().contains("decrypt"))
            #expect(badgeRooms == [room.rawValue])
            #expect(updates.allSatisfy { $0.request.sound == .none })
            #expect(updates.allSatisfy { $0.request.interruption == .passive })
        }
    }
}

/// The silent updates that follow a placeholder or summary once its keys arrive (PN 1.7.6).
enum DecryptedUpdates {
    /// The adds of `shown`'s identifier after it, once one carries a DM's text (a placeholder), or at once for a
    /// summary, whose count does not change.
    static func wait(after shown: CenterAdd, in center: CenterRecords) async throws -> [CenterAdd] {
        guard shown.kind == .event else {
            return []
        }
        return try await eventuallyFinds("the placeholder is updated with its text", timeout: .seconds(60), interval: .milliseconds(200)) {
            let adds = try center.adds().filter { $0.request.identifier == shown.request.identifier }
            return adds.contains { $0.text.contains("-s53") } ? Array(adds.dropFirst()) : nil
        }
    }
}
