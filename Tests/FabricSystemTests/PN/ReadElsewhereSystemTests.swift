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

/// Withdrawals and updates that reach notifications whichever role posted them (PN 1.7.8, 1.8.5, 1.11.3; PN-S10,
/// PN-S12, PN-S22, PN-S23, PN-S30 to PN-S32; C2, C42, C43) on the in-process `HostRig`: bob, carol and the account's
/// other device (`CatchUpRig`) are in-process peers of the rig's server, the other device's receipts and marks are
/// "read elsewhere", bob's redactions and edits are his events, and every read of the one shared center, the store or
/// the server follows a settle, so it sees the members' final word with no wall-clock wait. A time without network is
/// the account's `/sync`s held at the server (`RigNight`), or every request of the account timing out
/// (`RigOutage`) where its writes must wait too.
@Suite(.scratchDirectory)
struct ReadElsewhereSystemTests {
    /// PN-S10, in each ownership layout: a threaded receipt (thread ID of the root) at the thread reply withdraws only
    /// the reply's notification; a private receipt at the first message withdraws it; a public receipt at the last
    /// message withdraws the rest. Each receipt reaches the owner in the response that also carries a marker message
    /// bob sends right after it, and each withdrawal is done by the layout's withdrawing role, exactly once per
    /// notification; every post is the posting role's.
    @Test(arguments: RigOwnershipLayout.allCases)
    func readElsewhereWithdrawsInEveryRigOwnershipLayout(layout: RigOwnershipLayout) async throws {
        try await HostRig.with(named: "s10-\(layout.rawValue)") { rig in
            // Arrange
            let hosts = try await layout.start(rig)
            let catchUp = hosts.catchUp
            let room = try await catchUp.groupRooms(1)[0]
            let first = try await catchUp.bob.send(text: "first-s10", in: room)
            let root = try await catchUp.bob.send(text: "root-s10", in: room)
            let reply = try await catchUp.bob.send(threadReply: "reply-s10", root: root, in: room)
            let last = try await catchUp.bob.send(text: "last-s10", in: room)
            try await catchUp.settlePresented()
            let texts = ["first-s10", "root-s10", "reply-s10", "last-s10"]
            let posted = try rig.center.eventAdds(byText: texts)
            let owner = try await layout.handOver(hosts, in: rig)

            // Act
            try await Self.read(reply, thread: root, then: "marker-1-s10", in: room, catchUp: catchUp)
            let afterThreaded = try rig.center.delivered(among: texts)
            try await Self.read(first, type: "m.read.private", then: "marker-2-s10", in: room, catchUp: catchUp)
            let afterPrivate = try rig.center.delivered(among: texts)
            try await Self.read(last, then: "marker-3-s10", in: room, catchUp: catchUp)
            let afterPublic = try rig.center.delivered(among: texts)
            let withdrawers = try rig.center.removers(of: Array(posted.allAdds.identifiers))

            // Assert
            #expect(posted.count == 4)
            #expect(posted.allAdds.identifiers.count == 4)
            #expect(posted.allAdds.presenters == [layout.postingRole])
            #expect(afterThreaded == ["first-s10", "root-s10", "last-s10"])
            #expect(afterPrivate == ["root-s10", "last-s10"])
            #expect(afterPublic.isEmpty)
            #expect(withdrawers == [String](repeating: layout.withdrawingRole, count: 4))
            #expect(owner.ending == nil)
        }
    }

    /// PN-S12: the agent cannot read the account's sealing key (its view of the keychain is locked); the app posts
    /// five messages of an encrypted direct room, the user dismisses the second, and the app quits. The key becomes
    /// readable and the agent owns; the other device reads the fifth message and the agent removes the four still
    /// delivered while no app runs; bob then edits the dismissed one and nothing for it is added again, its edited text
    /// included.
    @Test func agentMemberWithdrawsWhatTheQuitAppPostedAndNeverAddsADismissedMessageAgain() async throws {
        try await HostRig.with(named: "s12-sealed") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            try await agent.command("keychain", ["state": "locked"])
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let catchUp = try await CatchUpRig.make(in: rig, signingInThrough: app)
            let room = try await RigEncryptedRoom.make(catchUp)
            var events: [EventId] = []
            for index in 1...5 {
                events.append(try await catchUp.bob.send(text: "dm-\(index)-s12", in: room))
            }
            try await catchUp.settlePresented()
            let texts = RigTexts.numbered("dm", suffix: "s12", 1...5)
            let posted = try rig.center.eventAdds(byText: texts)
            let dismissed = try rig.center.identifier(containing: "dm-2-s12")
            try await app.dismiss(dismissed)
            let generation = try await app.waitForOwning(catchUp.account.key)
            _ = try await app.quit()
            try await agent.command("keychain", ["state": "unlocked"])
            try await agent.command("unlock")
            _ = try await agent.waitForOwning(catchUp.account.key, after: generation)
            try await catchUp.settlePresented()

            // Act
            try await catchUp.elsewhere.receipt(events[4], in: room)
            try await catchUp.settlePresented()
            let deliveredAfterRead = try rig.center.delivered(among: texts)
            try await catchUp.bob.send(editOf: events[1], body: "dm-2-s12 edited", in: room)
            try await catchUp.bob.send(text: "marker-s12", in: room)
            try await catchUp.settlePresented()
            let removers = try rig.center.removers(of: Array(posted.allAdds.identifiers))

            // Assert
            #expect(posted.count == 5)
            #expect(posted.allAdds.presenters == ["app"])
            #expect(try rig.center.addsAfterDismissal(of: dismissed) == 0)
            #expect(try rig.center.eventAdds(containing: "dm-2-s12 edited").isEmpty)
            #expect(removers == ["agent", "agent", "agent", "agent"])
            #expect(deliveredAfterRead.isEmpty)
            #expect(try rig.center.delivered(among: texts).isEmpty)
        }
    }

    /// PN-S22: a redaction withdraws its notification; a message sent and redacted while the app has no network is
    /// never posted (the only event add after the network returns is the next message's, the flush aside); an edit adds
    /// no new identifier, only one silent passive update of the same one with the new text.
    @Test func redactionWithdrawsAndEditUpdatesInPlace() async throws {
        try await HostRig.with(named: "s22-redact") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.pairRooms(1)[0]
            let redacted = try await catchUp.bob.send(text: "redacted-s22", in: room)
            let edited = try await catchUp.bob.send(text: "edited-s22", in: room)
            try await catchUp.settlePresented()
            let postedBefore = try rig.center.delivered(among: ["redacted-s22", "edited-s22"])

            // Act
            try await catchUp.bob.redact(redacted, in: room)
            try await catchUp.settlePresented()
            let afterRedaction = try rig.center.isDelivered(containing: "redacted-s22")
            let night = try await RigNight.begin(catchUp, flush: room, rest: .awake)
            let addsBefore = try rig.center.adds().count
            let offline = try await catchUp.bob.send(text: "offline-s22", in: room)
            try await catchUp.bob.redact(offline, in: room)
            try await night.end(after: .seconds(5), rest: .awake)
            try await catchUp.bob.send(text: "after-s22", in: room)
            try await catchUp.settlePresented()
            let addsSinceReconnect = Array(try rig.center.adds().dropFirst(addsBefore)).of(.event).excluding("flush")
            let offlinePlacements = try await catchUp.owner.eventStates([offline], account: catchUp.account.key)
            try await catchUp.bob.send(editOf: edited, body: "edited-s22 new text", in: room)
            try await catchUp.settlePresented()
            let update = try #require(try rig.center.eventAdds(containing: "edited-s22 new text").first)
            let editedAdds = try rig.center.state().adds(of: update.request.identifier)

            // Assert
            #expect(postedBefore == ["redacted-s22", "edited-s22"])
            #expect(!afterRedaction)
            #expect(offlinePlacements.first?.placements == 1)
            #expect(addsSinceReconnect.count == 1)
            #expect(addsSinceReconnect.first?.text.contains("after-s22") == true)
            #expect(editedAdds.count == 2)
            #expect(update.request.sound == .none)
            #expect(update.request.interruption == .passive)
            #expect(try rig.center.eventIdentifiers(containing: "edited-s22").count == 1)
        }
    }

    /// PN-S23: a thread reply is posted once, grouped under its thread (its thread identifier carries the root's); the
    /// reply action on it sends a message with `rel_type: m.thread` to the root, and that own reply withdraws the
    /// notification.
    @Test func threadReplyGroupedAndQuickReplyCarriesThread() async throws {
        try await HostRig.with(named: "s23-thread") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.pairRooms(1)[0]
            let root = try await catchUp.bob.send(text: "root-s23", in: room)
            try await catchUp.bob.send(threadReply: "reply-s23", root: root, in: room)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(byText: ["root-s23", "reply-s23"])
            let reply = try #require(posted["reply-s23"]?.first)
            let rootThread = try #require(posted["root-s23"]?.first?.request.threadIdentifier)

            // Act
            try await catchUp.owner.respond(to: reply, action: "reply", text: "answer-s23")
            try await catchUp.settlePresented()
            let sent = try #require(rig.serverMessages(in: room).first(body: "answer-s23"))
            let relation = sent.content.field("m.relates_to")
            let stillDelivered = try rig.center.isDelivered(containing: "reply-s23")

            // Assert
            #expect(posted["reply-s23"]?.count == 1)
            #expect(reply.request.threadIdentifier != rootThread)
            #expect(reply.request.threadIdentifier.hasPrefix(rootThread))
            #expect(relation?.field("rel_type")?.textValue == "m.thread")
            #expect(relation?.field("event_id")?.textValue == root.rawValue)
            #expect(!stillDelivered)
        }
    }

    /// PN-S30: three rooms, each marked unread by the other device, are shown and read in the app while every request
    /// of the account times out (the receipt gate sees each room's newest row visible to an attentive user, and
    /// the app reports a receipt for each); the app quits, the agent owns, and the network comes back with only the
    /// agent running: the agent sends the three receipts, which the server holds for the newest message of each room,
    /// and the three marked-unread flags are cleared in the store and on the server (PN 1.11.3: opening a room resets
    /// its flag, applied locally at import and published by whichever process owns the account).
    @Test func offlineReadsFlushedByTheAgentMemberAfterQuit() async throws {
        try await HostRig.with(named: "s30-offline-reads") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            let catchUp = try await CatchUpRig.make(in: rig, signingInThrough: app)
            let rooms = try await catchUp.pairRooms(3)
            var newest: [EventId] = []
            for (index, room) in rooms.enumerated() {
                try await catchUp.elsewhere.markUnread(room)
                newest.append(try await catchUp.bob.send(text: "room-\(index + 1)-s30", in: room))
            }
            try await catchUp.settlePresented()
            let markedBefore = try catchUp.store.markedUnread(of: rooms)
            let generation = try await app.waitForOwning(catchUp.account.key)
            let outage = RigOutage.begin(catchUp)

            // Act
            for (room, event) in zip(rooms, newest) {
                try await app.showRoom(room, rows: [event], account: catchUp.account.key)
                try await rig.time.settle()
            }
            let gated = app.receiptRooms
            _ = try await app.quit()
            _ = try await agent.waitForOwning(catchUp.account.key, after: generation)
            try await outage.end(waking: agent)
            let receipts = try await catchUp.elsewhere.ownReceipts(in: rooms)
            let flags = try catchUp.store.markedUnread(of: rooms)
            let serverFlags = try await catchUp.elsewhere.markedUnread(rooms)

            // Assert
            #expect(markedBefore == [true, true, true])
            #expect(gated == RigTexts.identifiers(of: rooms))
            #expect(receipts == newest)
            #expect(flags == [false, false, false])
            #expect(serverFlags == [false, false, false])
        }
    }

    /// PN-S31: the server reports 99 notifications and 42 highlights in every joined room's `unread_notifications`;
    /// after three messages (one a mention) and no reads, the room's stored counts are 3 notifications and 1
    /// highlight, and the rooms the Dock badge counts are exactly that room (the oracle: bob's sends and no reads).
    @Test func localCountsIgnoreInjectedServerCounts() async throws {
        try await HostRig.with(named: "s31-counts") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.groupRooms(1)[0]
            rig.server.shape(
                .sync,
                .setting(JSONPath(.key("rooms"), .key("join"), .each, .key("unread_notifications")), ["notification_count": 99, "highlight_count": 42]))

            // Act
            try await catchUp.bob.send(text: "one-s31", in: room)
            try await catchUp.bob.send(mention: "two-s31", of: catchUp.account.user.userId, in: room)
            try await catchUp.bob.send(text: "three-s31", in: room)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(byText: ["one-s31", "two-s31", "three-s31"])
            let counts = try catchUp.store.counts(of: room)
            let badgeRooms = try catchUp.store.roomsWithNotifications()

            // Assert
            #expect(posted.count == 3)
            #expect(counts?.notify == 3)
            #expect(counts?.highlight == 1)
            #expect(badgeRooms == [room.rawValue])
        }
    }

    /// PN-S32: thirty messages arrive while the app's `/sync`s are held for a few seconds (the server reporting each
    /// event's age, as tuwunel does, so the young messages of the gap are live), so the reconnecting response is limited and its gap holds the first twenty; the other device's receipt at message 5 arrives in that response,
    /// before the event it names is placed. The notification gap fill then places messages 1 to 10: messages 1 to 5
    /// are never posted (read once their event arrives) and 6 to 10 are. A later receipt at message 2 (older) leaves the
    /// position unchanged: messages 1 to 5 are still never posted and 6 to 10 stay delivered.
    @Test func receiptBeforeEventAndOlderReceiptsNeverMoveBack() async throws {
        try await HostRig.with(named: "s32-early") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let room = try await catchUp.pairRooms(1)[0]
            RigAges.reportFromServerClock(rig.server)
            let night = try await RigNight.begin(catchUp, flush: room, rest: .awake)
            let events = try await catchUp.bob.send(burst: 30, prefix: "burst-s32", in: room)
            try await catchUp.readElsewhere(events[4], in: room)
            let read = RigTexts.burst("burst-s32", count: 5)
            let unread = Array(RigTexts.burst("burst-s32", count: 10).dropFirst(5))

            // Act
            try await night.end(after: .seconds(5), rest: .awake)
            let placements = try await catchUp.owner.eventStates(Array(events.prefix(10)), account: catchUp.account.key)
            let readEarly = try catchUp.eventAdds(byText: read)
            let shownEarly = try catchUp.eventAdds(byText: unread)
            try await catchUp.readElsewhere(events[1], in: room)
            try await catchUp.bob.send(text: "marker-s32", in: room)
            try await catchUp.settlePresented()
            let readAfterOlder = try catchUp.eventAdds(byText: read)
            let deliveredAfterOlder = try rig.center.delivered(among: unread)

            // Assert
            #expect(placements.count == 10)
            #expect(placements.placedOnce)
            #expect(readEarly.isEmpty)
            #expect(shownEarly.count == 5)
            #expect(readAfterOlder.isEmpty)
            #expect(deliveredAfterOlder == Set(unread))
            #expect(try catchUp.store.candidateStates(of: events[4]) == [CandidateCode.suppressed])
        }
    }

    /// Has the account's other device send a receipt of `type` for `event` (in `thread` when given), then bob send
    /// `marker`, so the next response carries both, and settles the rig past the reconciler's coalescing.
    private static func read(
        _ event: EventId, type: String = "m.read", thread: EventId? = nil, then marker: String, in room: RoomId, catchUp: CatchUpRig
    ) async throws {
        catchUp.rig.model.holdSyncs(of: catchUp.account.user)
        try await catchUp.elsewhere.receipt(event, in: room, type: type, thread: thread?.rawValue)
        try await catchUp.bob.send(text: marker, in: room)
        catchUp.rig.model.releaseSyncs(of: catchUp.account.user)
        try await catchUp.settlePresented()
    }
}

/// Which role posts and which withdraws in PN-S10 on the rig (PN 1.8.5: a handover transfers nothing; the new owner's
/// reconciler starts from the same rows and the same delivered list).
enum RigOwnershipLayout: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Only an app member runs.
    case appOnly
    /// Only an agent member runs.
    case agentOnly
    /// The agent posts; an app then launches and owns, and withdraws.
    case agentPostsAppWithdraws
    /// The app posts with an agent standing by; the app quits, the agent owns and withdraws.
    case appPostsAgentWithdraws

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The presenter label expected on the withdrawals.
    var withdrawingRole: String {
        switch self {
        case .appOnly, .agentPostsAppWithdraws: "app"
        case .agentOnly, .appPostsAgentWithdraws: "agent"
        }
    }

    /// The presenter label expected on the posts.
    var postingRole: String {
        switch self {
        case .appOnly, .appPostsAgentWithdraws: "app"
        case .agentOnly, .agentPostsAppWithdraws: "agent"
        }
    }

    /// Launches the members the layout posts with and signs the account in; returns them once the poster owns.
    func start(_ rig: HostRig) async throws -> RigLayoutHosts {
        IdleServer.answer(rig.server)
        switch self {
        case .appOnly:
            return RigLayoutHosts(catchUp: try await CatchUpRig.make(in: rig, signingInThrough: try await rig.launch(.app)), standby: nil)
        case .agentOnly, .agentPostsAppWithdraws:
            return RigLayoutHosts(catchUp: try await CatchUpRig.make(in: rig, signingInThrough: try await rig.launch(.agent)), standby: nil)
        case .appPostsAgentWithdraws:
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            return RigLayoutHosts(catchUp: try await CatchUpRig.make(in: rig, signingInThrough: try await rig.launch(.app)), standby: agent)
        }
    }

    /// Moves ownership to the withdrawing role once the posts are in; returns the member that owns afterwards, once
    /// the rig settled.
    func handOver(_ hosts: RigLayoutHosts, in rig: HostRig) async throws -> RigHost {
        let account = hosts.catchUp.account.key
        let poster = hosts.catchUp.owner
        let generation = try await poster.waitForOwning(account)
        switch self {
        case .appOnly, .agentOnly:
            return poster
        case .agentPostsAppWithdraws:
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(account, after: generation)
            try await hosts.catchUp.settlePresented()
            return app
        case .appPostsAgentWithdraws:
            guard let agent = hosts.standby else {
                throw HarnessFailure.malformed(what: "the layout", reason: "no agent stands by")
            }
            _ = try await poster.quit()
            _ = try await agent.waitForOwning(account, after: generation)
            try await hosts.catchUp.settlePresented()
            return agent
        }
    }
}

/// The members of a rig layout.
struct RigLayoutHosts: Sendable {
    /// The account and the member that owns while the posts arrive (`owner`).
    let catchUp: CatchUpRig
    /// An agent member standing by, when the layout has one.
    let standby: RigHost?
}

/// An encrypted room bob made inviting a rig account, which the account's other device joined; bob has published his
/// keys, so he shares each Megolm session over Olm with the account's devices.
enum RigEncryptedRoom {
    /// Makes it; returns once the rig settled.
    static func make(_ catchUp: CatchUpRig) async throws -> RoomId {
        try await catchUp.bob.uploadKeys()
        let room = try await catchUp.bob.createRoom(inviting: [catchUp.account.user.userId], encrypted: true)
        try await catchUp.otherDevice.join(room)
        try await catchUp.bob.sync()
        try await catchUp.settlePresented()
        return room
    }
}

/// A time the account has no network at all (PN-S30), as a black-holed network looks to a client: every request of the
/// account's owners times out at the server (`ServerFault.timedOut`), writes included, until the outage ends; requests
/// already parked there (the long poll) time out at once. A `notConnected` answer is not used: a member meets it with
/// a wait for a network path change that only the platform ends, so the rig would never settle.
struct RigOutage: Sendable {
    /// The account.
    let catchUp: CatchUpRig

    /// The patterns of every request the account's owners make: a member's requests reach the rig's server through
    /// its HTTP transport with the account's token (`ServerCaller.bearer`), an in-process sender's under the account's
    /// key (`ServerCaller.account`).
    private var patterns: [RequestPattern] {
        var patterns: [RequestPattern] = []
        for caller in [CallerPattern.only(.account(catchUp.account.key)), .only(.bearer(catchUp.account.user.accessToken))] {
            for method in [FabricAPI.HTTPMethod.get, .post, .put, .delete] {
                patterns.append(RequestPattern(method, pathPrefix: "/_matrix/", caller: caller))
            }
        }
        return patterns
    }

    /// Takes the network away and settles the rig.
    static func begin(_ catchUp: CatchUpRig) -> RigOutage {
        let outage = RigOutage(catchUp: catchUp)
        for pattern in outage.patterns {
            catchUp.rig.server.answerAlways(pattern, with: .fault(.timedOut))
        }
        return outage
    }

    /// Brings the network back, delivers `didWake` to `host` (a wake starts a network epoch, PN 1.3.6, so its waiting
    /// requests go out again at once), and settles the rig past the reconciler's coalescing.
    func end(waking host: RigHost) async throws {
        for pattern in patterns {
            catchUp.rig.server.stopAnswering(pattern)
        }
        try await host.command("wake")
        try await catchUp.settlePresented()
    }
}

extension RigHost {
    /// The rooms of the member's `receipt` events, in order: the receipts its gate decided.
    var receiptRooms: [String] {
        var rooms: [String] = []
        for event in events(named: "receipt") {
            if let room = try? event.data.decode(String.self, at: "room") {
                rooms.append(room)
            }
        }
        return rooms
    }

    /// Delivers the response `action` with the reply `text` to the notification of `add`, as the platform hands it to
    /// this member's delegate; returns the outcome.
    @discardableResult
    func respond(to add: CenterAdd, action: String, text: String) async throws -> String {
        let arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "identifier", value: .string(add.request.identifier.rawValue)),
            JSONObject.Member(key: "category", value: .string(add.request.category.rawValue)), JSONObject.Member(key: "action", value: .string(action)),
            JSONObject.Member(key: "activation", value: .string(add.request.activation.text)), JSONObject.Member(key: "text", value: .string(text)),
        ]
        return try await command("respond", .object(JSONObject(members: arguments))).decode(String.self, at: "outcome")
    }
}

extension RigClient {
    /// The event of the user's own `m.read` receipt in each of `rooms`, as the server holds them; a room without one
    /// fails.
    func ownReceipts(in rooms: [RoomId]) async throws -> [EventId] {
        var found: [EventId] = []
        for room in rooms {
            guard let receipt = try await ownReceipt(in: room) else {
                throw RigCatchUpFailure.refused("no receipt of the user in \(room.rawValue)")
            }
            found.append(receipt)
        }
        return found
    }

    /// The `m.marked_unread` flag of each of `rooms` as the server holds it.
    func markedUnread(_ rooms: [RoomId]) async throws -> [Bool] {
        var found: [Bool] = []
        for room in rooms {
            found.append(try await markedUnread(room))
        }
        return found
    }
}

extension StoreRows {
    /// The stored marked-unread flag of each of `rooms` (false for a room without counts).
    func markedUnread(of rooms: [RoomId]) throws -> [Bool] {
        var found: [Bool] = []
        for room in rooms {
            found.append(try counts(of: room)?.markedUnread ?? false)
        }
        return found
    }
}

extension [EventState] {
    /// Whether every event is placed exactly once.
    var placedOnce: Bool {
        for state in self where state.placements != 1 {
            return false
        }
        return true
    }
}
