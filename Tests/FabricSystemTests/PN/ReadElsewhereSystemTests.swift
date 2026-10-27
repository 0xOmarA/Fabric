import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Withdrawals and updates that reach notifications whichever role posted them (PN 1.7.8, 1.8.5; PN-S10, PN-S12,
/// PN-S22, PN-S23, PN-S30 to PN-S32; C2, C42, C43): the second session's receipts and nio's redactions and edits,
/// observed at the one shared center.
@Suite(.serialized, .scratchDirectory)
struct ReadElsewhereSystemTests {

    /// PN-S22: a redaction withdraws its notification; a message sent and redacted while Fabric is offline is never
    /// posted (nothing is added between reconnecting and the next message's notification); an edit adds no new
    /// identifier, only one silent passive update of the same one with the new text.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func redactionWithdrawsAndEditUpdatesInPlace() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("redact", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let redacted = try await bob.sendText("redacted-s22", to: room)
            try await center.waitForEvents(["redacted-s22"])
            let edited = try await bob.sendText("edited-s22", to: room)
            try await center.waitForEvents(["edited-s22"])

            // Act
            try await bob.redact(redacted, in: room)
            try await center.waitUntilGone(containing: "redacted-s22")
            let network = try await Offline.begin(scenario, account: account, through: app) { try await bob.sendText("flush-s22", to: room) }
            let offline = try await bob.sendText("offline-s22", to: room)
            try await bob.redact(offline, in: room)
            let addsBefore = try center.adds().count
            try await network.end(waking: [app])
            try await bob.sendText("after-s22", to: room)
            try await center.waitForEvents(["after-s22", "flush-s22"])
            try await scenario.waitForPlaced([offline], account: account, through: app)
            let addsSinceReconnect = try center.adds().dropFirst(addsBefore).filter { $0.kind == .event && !$0.text.contains("flush-s22") }
            try await bob.sendEdit(of: edited, body: "edited-s22 new text", to: room)
            let update = try await center.waitForAdd("the edit's update") { $0.text.contains("edited-s22 new text") }
            let editedAdds = try center.adds().filter { $0.request.identifier == update.request.identifier }

            // Assert
            #expect(addsSinceReconnect.count == 1)
            #expect(addsSinceReconnect.first?.text.contains("after-s22") == true)
            #expect(editedAdds.count == 2)
            #expect(update.request.sound == .none)
            #expect(update.request.interruption == .passive)
            #expect(try center.eventIdentifiers(containing: "edited-s22").count == 1)
        }
    }

    /// PN-S23: a thread reply is posted once, grouped under its thread (its thread identifier carries the root); the
    /// reply action on it sends a message with `rel_type: m.thread` to the root, and that own reply withdraws the
    /// notification.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func threadReplyGroupedAndQuickReplyCarriesThread() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("thread", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let root = try await bob.sendText("root-s23", to: room)
            let rootPost = try await center.waitForEvents(["root-s23"])
            try await bob.sendThreadReply("reply-s23", root: root, to: room)
            let replyPost = try await center.waitForEvents(["reply-s23"])
            let reply = try #require(replyPost["reply-s23"]?.first)

            // Act
            try await app.respond(to: reply, action: "reply", text: "answer-s23")
            let sent = try await eventuallyFinds("the reply reaches the server", timeout: .seconds(60), interval: .milliseconds(300)) {
                try await scenario.serverMessages(in: room, as: bob.account).first { event in
                    (try? event.member("content").decode(String.self, at: "body")) == "answer-s23"
                }
            }
            let relation = sent[JSONKey("content")]?[JSONKey("m.relates_to")]
            try? await center.waitUntilGone(containing: "reply-s23", timeout: .seconds(30))
            let stillDelivered = try center.isDelivered(containing: "reply-s23")

            // Assert
            #expect(replyPost["reply-s23"]?.count == 1)
            #expect(reply.request.threadIdentifier != rootPost["root-s23"]?.first?.request.threadIdentifier)
            #expect(reply.request.threadIdentifier.hasPrefix(rootPost["root-s23"]?.first?.request.threadIdentifier ?? "-"))
            #expect(relation.flatMap { try? $0.decode(String.self, at: "rel_type") } == "m.thread")
            #expect(relation.flatMap { try? $0.decode(EventId.self, at: "event_id") } == root)
            #expect(!stillDelivered)
        }
    }

    /// PN-S31: the proxy rewrites every room's `unread_notifications` to 99 notifications and 42 highlights; after
    /// three messages (one a mention) and no reads, the room's stored counts are 3 notifications and 1 highlight, and
    /// the rooms the Dock badge counts are exactly that room (the oracle: nio's sends and no reads).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func localCountsIgnoreInjectedServerCounts() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("counts", through: app)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Counts", by: bob.account, members: [account.user, carol])
            try await bob.syncOnce()
            try await scenario.proxy.addRule(
                SystemSync.any,
                .rewrite([
                    .set(path: "rooms/join/*/unread_notifications/notification_count", value: 99),
                    .set(path: "rooms/join/*/unread_notifications/highlight_count", value: 42),
                ]))

            // Act
            var events: [EventId] = []
            events.append(try await bob.sendText("one-s31", to: room))
            events.append(try await bob.sendMention("two-s31", of: account.user.userID, to: room))
            events.append(try await bob.sendText("three-s31", to: room))
            try await scenario.waitForPlaced(events, account: account, through: app)
            try await CenterRecords(file: scenario.center).waitForEvents(["one-s31", "two-s31", "three-s31"])
            let store = StoreRows(account, in: scenario)
            let counts = try await eventuallyFinds("the room's counts", timeout: .seconds(30), interval: .milliseconds(200)) {
                try store.counts(of: room).flatMap { $0.notify == 3 ? $0 : nil }
            }
            let badgeRooms = try store.roomsWithNotifications()

            // Assert
            #expect(counts.notify == 3)
            #expect(counts.highlight == 1)
            #expect(badgeRooms == [room.rawValue])
        }
    }

    /// PN-S32: thirty messages arrive while Fabric is offline, so the reconnecting response is limited and its gap holds
    /// the first twenty; the second session's receipt at message 5 arrives in that response, before the event it names
    /// is placed. The notification gap fill then places messages 1 to 10: messages 1 to 5 are never posted (read once
    /// their event arrives) and 6 to 10 are. A later receipt at message 2 (older) leaves the position unchanged:
    /// messages 3 to 5 are still never posted and 6 to 10 stay delivered.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func receiptBeforeEventAndOlderReceiptsNeverMoveBack() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("early", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let second = try await SecondSession.login(account.user, in: scenario)
            let center = CenterRecords(file: scenario.center)
            let network = try await Offline.begin(scenario, account: account, through: app) { try await bob.sendText("flush-s32", to: room) }
            let events = try await bob.sendBurst(30, prefix: "burst-s32", to: room)
            try await second.receipt(events[4], in: room)

            // Act
            try await network.end(waking: [app])
            try await scenario.waitForPlaced(Array(events.prefix(10)), account: account, through: app)
            try await center.waitForEvents((5..<10).map { BurstText.text("burst-s32", $0) })
            let readEarly = try (0..<5).flatMap { try center.eventAdds(containing: BurstText.text("burst-s32", $0)) }
            try await second.receipt(events[1], in: room)
            try await bob.sendText("marker-s32", to: room)
            try await center.waitForEvents(["marker-s32"])
            let afterOlder = try (5..<10).map { try center.isDelivered(containing: BurstText.text("burst-s32", $0)) }
            let readAfterOlder = try (0..<5).flatMap { try center.eventAdds(containing: BurstText.text("burst-s32", $0)) }

            // Assert
            #expect(readEarly.isEmpty)
            #expect(readAfterOlder.isEmpty)
            #expect(afterOlder.allSatisfy { $0 })
            #expect(try StoreRows(account, in: scenario).candidateStates(of: events[4]) == [CandidateCode.suppressed])
        }
    }
}

extension SystemScenario {
    /// Sets `m.marked_unread` on `room` as `user` (the room account data the spec defines, v1.12).
    func markUnread(_ room: RoomId, as user: TestAccount) async throws {
        _ = try await instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/user/\(user.userID.rawValue)/rooms/\(room.rawValue)/account_data/m.marked_unread",
                body: ["unread": true]),
            as: user
        ).requiring(status: 200..<300, path: "account_data")
    }

    /// The `unread` value of `user`'s `m.marked_unread` on `room` as the server holds it (false when absent, spec).
    func markedUnread(_ room: RoomId, as user: TestAccount) async throws -> Bool {
        let response = try await instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(user.userID.rawValue)/rooms/\(room.rawValue)/account_data/m.marked_unread"),
            as: user)
        guard response.status != 404 else {
            return false
        }
        return try response.requiring(status: 200..<300, path: "account_data").document().root.decode(Bool.self, at: "unread")
    }
}

extension SystemHost {
    /// Publishes attention facts of an attentive user (key window, active session, input a second ago) looking at
    /// `room` at its live edge with `rows` visible for two seconds.
    func showRoom(_ room: RoomId, rows: [EventId], account: SystemAccount, thread: EventId? = nil, liveEdge: String = "visible") async throws {
        var timeline: [JSONObject.Member] = [
            JSONObject.Member(key: "account", value: .string(account.key.rawValue)), JSONObject.Member(key: "room", value: .string(room.rawValue)),
            JSONObject.Member(key: "liveEdge", value: .string(liveEdge)),
            JSONObject.Member(key: "rows", value: .array(rows.map { ["event": .string($0.rawValue), "visibleSinceMilliseconds": -2_000] })),
        ]
        if let thread {
            timeline.append(JSONObject.Member(key: "thread", value: .string(thread.rawValue)))
        }
        try await command(
            "attention",
            ["window": "keyAndVisible", "session": "active", "lastInputMilliseconds": -1_000, "timeline": .object(JSONObject(members: timeline))])
    }
}
