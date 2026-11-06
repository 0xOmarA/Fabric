import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Late keys, placeholders and decryption across owners (PN 1.7.6; PN-S37; C4) against tuwunel and nio. The
/// withheld-key scenarios (PN-S8, PN-S9, PN-S53) are `DecryptionRigTests`, on the in-process rig, the grace crossed by
/// advancing its clocks.
@Suite(.serialized, .scratchDirectory)
struct DecryptionNotificationSystemTests {

    /// PN-S37: the agent decrypts nio's first DM (an Olm session from nio's device now exists in the store); an app
    /// launches and owns; nio rotates its Megolm session, so the next DM's key comes over that Olm session, which the
    /// app decrypts from the agent's committed state without restarting: the DM is posted with its text by the app.
    @Test(.timeLimit(.minutes(5)))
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
}

/// Withheld room keys on the in-process `HostRig` (PN 1.7.6; PN-S8, PN-S9, PN-S53; C4): bob is an `InProcessPeer` that
/// encrypts with Megolm and shares each session's key over Olm; the server answers the to-device request that carries
/// a key without delivering it (`RigKeys.withholdNext`) and delivers it when the test lets it go
/// (`RigKeys.release`), so a key arrives exactly when the test says. The 8 s decryption grace runs on the owner's
/// manual clock, which the rig moves.
@Suite(.scratchDirectory)
struct DecryptionRigTests {
    /// PN-S8: a direct message whose key is held past the 8 s grace is shown as a placeholder (category
    /// `placeholder`, no message text) at the grace's end and not 1 ms before; once the key arrives it is updated in
    /// place: the same identifier added again as a silent passive message with the text. A message whose key arrives
    /// 5 s after it was placed is never a placeholder: one add, the message with its text, and the room's only
    /// placeholder stays the first message's.
    @Test func lateRoomKeyUpgradesThePlaceholderInPlaceAndAQuickKeyShowsNone() async throws {
        try await HostRig.with(named: "s8-late-key") { rig in
            // Arrange
            let keys = try await RigKeys.make(in: rig, role: .app)
            let late = try await keys.withheldMessage("late-s8")
            try await rig.time.advance(by: LedgerGrace.decryption - .milliseconds(1))
            let beforeGrace = try keys.catchUp.center().adds.filter { $0.kind == .event }
            try await rig.time.advance(by: .milliseconds(1) + PresentationReconciler.coalescing)
            let placeholder = try #require(try keys.catchUp.center().adds.first { $0.request.category == .placeholder })

            // Act
            try await keys.release(late)
            let lateAdds = try keys.catchUp.center().adds(of: placeholder.request.identifier)
            await keys.catchUp.bob.rotate(keys.room)
            let quick = try await keys.withheldMessage("quick-s8")
            try await rig.time.advance(by: .seconds(5))
            try await keys.release(quick)
            try await rig.time.advance(by: .seconds(5))
            let adds = try keys.catchUp.center().adds.filter { $0.kind == .event }
            let quickAdds = adds.filter { $0.text.contains("quick-s8") }

            // Assert
            #expect(beforeGrace.isEmpty)
            #expect(!placeholder.text.contains("late-s8"))
            #expect(lateAdds.count == 2)
            #expect(lateAdds.last?.text.contains("late-s8") == true)
            #expect(lateAdds.last?.request.category == .message)
            #expect(lateAdds.last?.request.sound == NotificationSound.none)
            #expect(lateAdds.last?.request.interruption == .passive)
            #expect(quickAdds.count == 1)
            #expect(quickAdds.first?.request.category == .message)
            #expect(adds.filter { $0.request.category == .placeholder }.count == 1)
        }
    }

    /// PN-S9: a direct message whose key is withheld is placed by the agent, which starts its own grace; an app
    /// launches and owns before any time passes, so the agent's grace never ends on its clock, and the app inherits the
    /// candidate with no grace instant of its own (a previous owner's, PN 1.7.6). The key then reaches the app: the
    /// message has one identifier, every add of it is silent, the last one carries its text and is the app's.
    @Test func lateKeyAfterAnOwnerChangePostsSilentlyFromTheNewOwner() async throws {
        try await HostRig.with(named: "s9-handover-key") { rig in
            // Arrange
            let keys = try await RigKeys.make(in: rig, role: .agent)
            let withheld = try await keys.withheldMessage("handover-s9")

            // Act
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(keys.catchUp.account.key)
            try await keys.catchUp.settlePresented()
            try await keys.release(withheld)
            try await rig.time.advance(by: .seconds(10))
            let adds = try keys.catchUp.center().adds.filter { $0.kind == .event }
            let identifiers = adds.identifiers

            // Assert
            #expect(identifiers.count == 1)
            #expect(adds.sounding.isEmpty)
            #expect(adds.last?.text.contains("handover-s9") == true)
            #expect(adds.last?.presenter == app.role.name)
        }
    }

    /// PN-S53: bob's keys of three direct messages he sends while the agent's machine sleeps are withheld (no network,
    /// more than 120 s): at the wake the room is notified as a placeholder or in its summary at once (a catch-up
    /// candidate takes no grace), with no "unable to decrypt" text; the rooms the badge counts are exactly the direct
    /// room; once the key arrives every later add of what was shown is silent and passive, and a placeholder carries
    /// the text.
    @Test func overnightUndecryptableMessagesAreNotifiedAtTheWakeAndUpdatedSilently() async throws {
        try await HostRig.with(named: "s53-overnight-keys") { rig in
            // Arrange
            let keys = try await RigKeys.make(in: rig, role: .agent)
            let night = try await RigNight.begin(keys.catchUp, flush: keys.room, rest: .asleep)
            await keys.catchUp.bob.rotate(keys.room)
            let withheld = try await keys.withheld(["dm-1-s53", "dm-2-s53", "dm-3-s53"])

            // Act
            try await night.end(rest: .asleep)
            let shown = try #require(
                try keys.catchUp.center().adds.first { add in
                    (add.kind == .event && add.request.category == .placeholder) || add.kind == .summary
                })
            let badgeRooms = try keys.catchUp.store.roomsWithNotifications()
            try await keys.release(withheld)
            let updates = Array(try keys.catchUp.center().adds(of: shown.request.identifier).dropFirst())

            // Assert
            #expect(!shown.text.lowercased().contains("decrypt"))
            #expect(badgeRooms == [keys.room.rawValue])
            #expect(updates.allSatisfy { $0.request.sound == NotificationSound.none })
            #expect(updates.allSatisfy { $0.request.interruption == .passive })
            #expect(shown.kind == .summary || updates.last?.text.contains("-s53") == true)
        }
    }
}

/// An encrypted direct room of a rig account and bob, with bob's room keys withheld at the server on demand.
struct RigKeys: Sendable {
    /// The account, its owner and its counterparts.
    let catchUp: CatchUpRig
    /// The encrypted direct room.
    let room: RoomId

    /// `POST`s of to-device messages, which carry room keys.
    static let toDevice = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/")

    /// An owner in `role` of a fresh account and an encrypted room bob made inviting it, which its other device joined;
    /// bob has published his keys and knows the account's devices; returns once the rig settled.
    static func make(in rig: HostRig, role: HostRole) async throws -> RigKeys {
        let catchUp = try await CatchUpRig.make(in: rig, role: role)
        try await catchUp.bob.uploadKeys()
        let room = try await catchUp.bob.createRoom(inviting: [catchUp.account.user.userId], encrypted: true)
        try await catchUp.otherDevice.join(room)
        try await catchUp.bob.sync()
        try await catchUp.settlePresented()
        return RigKeys(catchUp: catchUp, room: room)
    }

    /// Bob sends `text` with its session's key withheld from the account; returns the withheld key's exchange once
    /// the rig settled (the owner has placed the message).
    func withheldMessage(_ text: String) async throws -> [ServerExchange] {
        try await withheld([text])
    }

    /// Bob sends `texts` in one Megolm session (a fresh one: the caller rotates it first, or it is the room's first),
    /// its key withheld from the account; returns the withheld exchanges once the rig settled.
    func withheld(_ texts: [String]) async throws -> [ServerExchange] {
        let server = catchUp.rig.server
        let before = server.exchanges(matching: Self.toDevice).count
        server.enqueue(.response(.ok([:])), for: Self.toDevice)
        for text in texts {
            try await catchUp.bob.send(text: text, in: room)
        }
        try await catchUp.rig.time.settle()
        return Array(server.exchanges(matching: Self.toDevice).dropFirst(before))
    }

    /// Delivers the withheld to-device messages of `exchanges` meant for the owner's device, as a late network does,
    /// and settles the rig past the reconciler's coalescing.
    func release(_ exchanges: [ServerExchange]) async throws {
        let device = catchUp.account.user
        for exchange in exchanges {
            guard case .parsed(let document) = exchange.request.body.json, let messages = try? document.root.value() else {
                throw RigCatchUpFailure.refused("an unreadable to-device body")
            }
            let type = String(exchange.request.path.dropFirst("/_matrix/client/v3/sendToDevice/".count).prefix { $0 != "/" })
            guard let content = messages.field("messages")?.field(device.userId.rawValue)?.field(device.deviceId.rawValue) else {
                continue
            }
            catchUp.rig.model.deliverToDevice(type: type.removingPercentEncoding ?? type, content: content, from: catchUp.bob.userId, to: device)
        }
        try await catchUp.settlePresented()
    }
}

/// The ledger's grace periods (PN 1.3.5).
enum LedgerGrace {
    /// A live undecryptable candidate's decryption grace.
    static let decryption = Duration.seconds(8)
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
