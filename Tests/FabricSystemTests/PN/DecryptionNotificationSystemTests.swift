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

/// Decryption across owners (PN 1.7.6; PN-S37; C4) on the in-process `HostRig`: bob is an `InProcessPeer` that
/// encrypts with Megolm and shares each session's key over Olm, and every read follows a settle.
@Suite(.scratchDirectory)
struct DecryptionNotificationSystemTests {
    /// PN-S37: the agent decrypts bob's first DM (an Olm session from bob's device now exists in the store); an app
    /// launches and owns; bob rotates his Megolm session, so the next DM's key comes over that Olm session, which the
    /// app decrypts from the agent's committed state without restarting: the DM is posted once with its text by the
    /// app, as a message, and no new Olm session was made for it.
    @Test func newOwnerMemberDecryptsOverTheAgentsOlmSessionAndNotifiesWithoutRestart() async throws {
        try await HostRig.with(named: "s37-olm-owner") { rig in
            // Arrange
            let keys = try await RigKeys.make(in: rig, role: .agent)
            let catchUp = keys.catchUp
            try await catchUp.bob.send(text: "first-s37", in: keys.room)
            try await catchUp.settlePresented()
            let first = try rig.center.eventAdds(byText: ["first-s37"])
            let olmSessions = await catchUp.bob.counts.olmSessionsCreated
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(catchUp.account.key)
            try await catchUp.settlePresented()

            // Act
            await catchUp.bob.rotate(keys.room)
            let next = try await catchUp.bob.send(text: "next-s37", in: keys.room)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(byText: ["next-s37"])
            let states = try await app.eventStates([next], account: catchUp.account.key)
            let counts = await catchUp.bob.counts

            // Assert
            #expect(first["first-s37"]?.first?.presenter == "agent")
            #expect(first["first-s37"]?.first?.text.contains("first-s37") == true)
            #expect(posted["next-s37"]?.count == 1)
            #expect(posted["next-s37"]?.first?.presenter == "app")
            #expect(posted["next-s37"]?.first?.request.category == .message)
            #expect(posted["next-s37"]?.first?.text.contains("next-s37") == true)
            #expect(states.first?.body == "next-s37")
            #expect(counts.olmSessionsCreated == olmSessions)
            #expect(counts.megolmSessionsCreated == 2)
            #expect(!app.hasRunEnded)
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
            let beforeGrace = try keys.catchUp.center().adds.of(.event)
            try await rig.time.advance(by: .milliseconds(1) + PresentationReconciler.coalescing)
            let placeholder = try #require(try keys.catchUp.center().adds.ofCategory(.placeholder).first)

            // Act
            try await keys.release(late)
            let lateAdds = try keys.catchUp.center().adds(of: placeholder.request.identifier)
            await keys.catchUp.bob.rotate(keys.room)
            let quick = try await keys.withheldMessage("quick-s8")
            try await rig.time.advance(by: .seconds(5))
            try await keys.release(quick)
            try await rig.time.advance(by: .seconds(5))
            let adds = try keys.catchUp.center().adds.of(.event)
            let quickAdds = adds.containing("quick-s8")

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
            #expect(adds.ofCategory(.placeholder).count == 1)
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
            let adds = try keys.catchUp.center().adds.of(.event)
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
            let shown = try #require(try keys.catchUp.center().adds.firstPlaceholderOrSummary)
            let badgeRooms = try keys.catchUp.store.roomsWithNotifications()
            try await keys.release(withheld)
            let updates = Array(try keys.catchUp.center().adds(of: shown.request.identifier).dropFirst())

            // Assert
            #expect(!shown.text.lowercased().contains("decrypt"))
            #expect(badgeRooms == [keys.room.rawValue])
            #expect(Set(updates.sounds).isSubset(of: [NotificationSound.none]))
            #expect(Set(updates.interruptions).isSubset(of: [Interruption.passive]))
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
        try await encryptedRoom(of: try await CatchUpRig.make(in: rig, role: role))
    }

    /// `make(in:role:)`'s room for an account already owned (`catchUp`), with bob's keys published.
    static func encryptedRoom(of catchUp: CatchUpRig) async throws -> RigKeys {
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
