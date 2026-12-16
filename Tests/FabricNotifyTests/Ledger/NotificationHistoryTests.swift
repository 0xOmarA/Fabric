import FabricCore
import FabricJSON
@testable import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The stored, bounded history of highlight and notify decisions (PN 1.7.1 `notify_history`, CR-W7-19; owner decision
/// 16, answer 17): every decision that notifies for a readable message is recorded with its kind whatever became of
/// its notification. Mention search reads highlights newest first and excludes redacted and forgotten messages.
@Suite(.scratchDirectory)
struct NotificationHistoryTests {
    /// A member.
    static let alice = try! UserId("@alice:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// The first room.
    static let lounge = try! RoomId("!lounge:example.org")
    /// The second room.
    static let garden = try! RoomId("!garden:example.org")

    /// A highlight and a plain notifying message are recorded with their kinds, the user's own message is not; the
    /// highlight read lists the mention alone.
    @Test func everyNotifyingDecisionIsRecordedWithItsKind() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])

        // Act
        try await fixture.sync(
            Self.lounge,
            [.text("$plain", from: Self.alice, "hello"), .text("$mention", from: Self.bob, "hi", mentions: [LedgerFixture.me])],
            origin: LedgerOrigins.live())
        try await fixture.sync(Self.lounge, [.text("$own", from: LedgerFixture.me, "mine", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let stored = try await fixture.historyRows()
        let highlights = try await fixture.highlights()

        // Assert
        #expect(stored == ["$mention highlight", "$plain notify"])
        #expect(highlights.map(\.event.rawValue) == ["$mention"])
        #expect(try await fixture.roomNid(Self.lounge) == highlights.first?.room)
        #expect(highlights.first?.threadRoot == nil)
        await fixture.release()
    }

    /// A mention whose notification was withdrawn by a receipt and pruned, with its candidate, is still listed.
    @Test func mentionOutlivesItsPrunedNotification() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.sync(Self.lounge, [.text("$m1", from: Self.alice, "look", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        try await fixture.receipt(Self.lounge, at: try EventId("$m1"))

        // Act
        try await fixture.prune(retainedDecisions: 0, retainedCommits: 0)
        let presented = try await fixture.presented()
        let candidates = try await fixture.candidates(Self.lounge)
        let highlights = try await fixture.highlights()

        // Assert
        #expect(presented.isEmpty)
        #expect(candidates.isEmpty)
        #expect(highlights.map(\.event.rawValue) == ["$m1"])
        await fixture.release()
    }

    /// A mention read on another device before it could be shown (the user's later message in the same batch) never
    /// notifies, yet it is recorded.
    @Test func mentionReadBeforeItWasShownIsRecorded() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])

        // Act
        try await fixture.sync(
            Self.lounge, [.text("$m1", from: Self.alice, "look", mentions: [LedgerFixture.me]), .text("$own", from: LedgerFixture.me, "seen")],
            origin: LedgerOrigins.live())
        let candidate = try await fixture.candidate(Self.lounge, try EventId("$m1"))
        let highlights = try await fixture.highlights()

        // Assert
        #expect(candidate?.state == .suppressed(.readBeforeShown))
        #expect(highlights.map(\.event.rawValue) == ["$m1"])
        await fixture.release()
    }

    /// An encrypted mention has no record while it waits for its key, and is recorded as a highlight once it decrypts.
    @Test func encryptedMentionIsRecordedOnceDecrypted() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.lounge, [.encrypted("$e1", from: Self.alice)], origin: LedgerOrigins.live())
        let waiting = try await fixture.historyRows()

        // Act
        try await fixture.decrypt(
            Self.lounge, try EventId("$e1"), type: "m.room.message",
            content: ["msgtype": "m.text", "body": "psst", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]])
        let decrypted = try await fixture.historyRows()

        // Assert
        #expect(waiting.isEmpty)
        #expect(decrypted == ["$e1 highlight"])
        await fixture.release()
    }

    /// A live encrypted mention whose key does not come within its grace is shown as a placeholder, which records
    /// nothing; it is recorded as a highlight once it decrypts.
    @Test func mentionShownAsAPlaceholderIsRecordedOnceDecrypted() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.lounge, [.encrypted("$e1", from: Self.alice)], origin: LedgerOrigins.live())
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let shown = try await fixture.candidate(Self.lounge, try EventId("$e1"))
        let before = try await fixture.historyRows()

        // Act
        try await fixture.decrypt(
            Self.lounge, try EventId("$e1"), type: "m.room.message",
            content: ["msgtype": "m.text", "body": "psst", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]])
        let stored = try await fixture.historyRows()

        // Assert
        #expect(shown?.state == .placeholderShown)
        #expect(before.isEmpty)
        #expect(stored == ["$e1 highlight"])
        await fixture.release()
    }

    /// Later records win ties across rooms. Plain notifications do not set the floor for mention search.
    @Test func searchHighlightsAreNewestFirstAcrossRooms() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.createRoom(Self.garden, members: [Self.bob])
        try await fixture.sync(Self.lounge, [Self.plain("$n", from: Self.alice, at: 500),
                                             Self.mention("$a1", from: Self.alice, at: 1_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.garden, [Self.mention("$b2", from: Self.bob, at: 2_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.lounge, [Self.mention("$a2", from: Self.alice, at: 2_000)], origin: LedgerOrigins.live())

        // Act
        let window = try await fixture.searchWindow()

        // Assert
        #expect(window.eventIDs.map(\.rawValue) == ["$a2", "$b2", "$a1"])
        #expect(window.oldest == 1_000)
        #expect(!window.full)
        await fixture.release()
    }

    /// A redacted mention leaves search while its record still occupies retention space.
    @Test func redactedMentionLeavesTheReads() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.sync(Self.lounge, [.text("$m1", from: Self.alice, "look", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let before = try await fixture.searchWindow()

        // Act
        try await fixture.redact(Self.lounge, try EventId("$m1"))
        let after = try await fixture.searchWindow()

        // Assert
        #expect(before.eventIDs.map(\.rawValue) == ["$m1"])
        #expect(after.eventIDs.isEmpty)
        #expect(after.oldest == before.oldest)
        await fixture.release()
    }

    /// The prune keeps the newest records of each kind by the event's time, counting each kind on its own, so a busy
    /// room's notify records never push a mention out.
    @Test func pruneKeepsTheNewestRecordsOfEachKind() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(
            Self.lounge,
            [
                Self.mention("$h1", from: Self.alice, at: 1_000), Self.plain("$n1", from: Self.alice, at: 1_100), Self.plain("$n2", from: Self.alice, at: 1_200),
                Self.plain("$n3", from: Self.alice, at: 1_300), Self.mention("$h2", from: Self.alice, at: 2_000), Self.mention("$h3", from: Self.alice, at: 3_000),
                Self.plain("$n4", from: Self.alice, at: 4_000),
            ], origin: LedgerOrigins.live())

        // Act
        try await fixture.prune(NotifyPruneJob(retainedRecords: 2))
        let stored = try await fixture.historyRows()

        // Assert
        #expect(stored == ["$h2 highlight", "$h3 highlight", "$n3 notify", "$n4 notify"])
        await fixture.release()
    }

    /// A history record pins no integer (DC 16 "Interning"): once the reply's candidate is pruned, eviction may release
    /// the integers of the mention and of its thread root. The record still identifies both by event ID.
    @Test func evictedMentionKeepsItsThreadAfterItsIntegersAreReleased() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.sync(Self.lounge, [.text("$root", from: LedgerFixture.me, "topic")], origin: LedgerOrigins.live())
        try await fixture.sync(
            Self.lounge, [.text("$reply", from: Self.alice, "in thread", mentions: [LedgerFixture.me], thread: try EventId("$root"))],
            origin: LedgerOrigins.live())
        try await fixture.sync(Self.lounge, [.text("$later", from: LedgerFixture.me, "newest")], origin: LedgerOrigins.live())
        try await fixture.receipt(Self.lounge, at: try EventId("$reply"))
        try await fixture.prune(retainedDecisions: 0, retainedCommits: 0)
        let root = try #require(try await fixture.eventNid(try EventId("$root")))
        let reply = try #require(try await fixture.eventNid(try EventId("$reply")))
        let room = try #require(try await fixture.roomNid(Self.lounge))

        // Act
        let named = try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            var named = Set<EventNid>()
            for event in [root, reply] {
                if try LedgerCompaction.references(event, room: room, in: txn) {
                    named.insert(event)
                    continue
                }
                try txn.execute(TestEventRowDelete.event, event, effect: .bookkeeping)
                try txn.releaseEventReference(event)
            }
            return named
        }
        let released = [try await fixture.eventNid(try EventId("$root")), try await fixture.eventNid(try EventId("$reply"))]
        let highlights = try await fixture.highlights()

        // Assert
        #expect(try await fixture.candidates(Self.lounge).isEmpty)
        #expect(named.isEmpty)
        #expect(released == [nil, nil])
        #expect(highlights.map(\.event.rawValue) == ["$reply"])
        #expect(highlights.first?.room == room)
        #expect(highlights.first?.threadRoot == (try EventId("$root")))
        await fixture.release()
    }

    /// `@room` is a highlight from a sender the power levels allow to notify the room, by `m.mentions`
    /// (`.m.rule.is_room_mention`) or by the legacy body rule `.m.rule.roomnotif` of a server that still sends it; the
    /// same `m.mentions` from a member without that power only notifies.
    @Test func roomMentionFromAPermittedSenderIsAHighlightRecord() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, Self.legacyRoomRule.encoded(), effect: .changes([.pushRules: [.account]]))
        }
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.placeState(Self.lounge, Self.roomState(moderator: Self.alice))
        let roomMention: JSONValue = ["msgtype": "m.text", "body": "@room lunch", "m.mentions": ["room": true]]

        // Act
        try await fixture.sync(
            Self.lounge,
            [
                .event("$permitted", from: Self.alice, type: "m.room.message", content: roomMention),
                .event("$unpermitted", from: Self.bob, type: "m.room.message", content: roomMention),
                .event("$legacy", from: Self.alice, type: "m.room.message", content: ["msgtype": "m.text", "body": "@room are you there"]),
            ], origin: LedgerOrigins.live())
        let stored = try await fixture.historyRows()

        // Assert
        #expect(stored == ["$permitted highlight", "$legacy highlight", "$unpermitted notify"])
        await fixture.release()
    }

    /// Forget removes suppressed rings with the events, then clears only this room's history
    /// in bounded chunks. Earlier messages can have a history entry without a matching event.
    @Test func forgettingClearsRingsAndHistoryWithinTheRoomAndChunkLimit() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.createRoom(Self.garden, members: [Self.alice])
        try await fixture.sync(Self.lounge, [.text("$m0", from: Self.bob, "earlier", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        try await fixture.sync(Self.garden, [.text("$g1", from: Self.alice, "elsewhere", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        try await fixture.sync(
            Self.lounge,
            [
                .text("$m1", from: Self.alice, "look", mentions: [LedgerFixture.me]), .text("$p1", from: Self.alice, "chatter"),
                IgnoredRingLedgerTests.invite("$i1", call: "c1", invitee: Self.bob),
            ],
            origin: LedgerOrigins.live())
        let room = try #require(try await fixture.roomNid(Self.lounge))
        let events = [try #require(try await fixture.eventNid(try EventId("$m1"))), try #require(try await fixture.eventNid(try EventId("$i1")))]
        let ringsBefore = try await fixture.ignoredRings()
        let history = try await fixture.historyRows()

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try LedgerCompaction.eventsForgotten(events, room: Self.lounge, roomNid: room, in: &txn)
        }
        let afterEvents = try await fixture.historyRows()
        let ringsAfter = try await fixture.ignoredRings()
        var deletedPerChunk: [Int] = []
        for _ in 0..<3 {
            deletedPerChunk.append(
                try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
                    try LedgerCompaction.forgetRoomRows(Self.lounge, roomNid: room, limit: 2, in: &txn)
                })
        }
        let forgotten = try await fixture.historyRows()

        // Assert
        #expect(ringsBefore == ["$i1": .notForMe])
        #expect(history == ["$m0 highlight", "$g1 highlight", "$m1 highlight", "$p1 notify"])
        #expect(afterEvents == history)
        #expect(ringsAfter.isEmpty)
        #expect(deletedPerChunk == [2, 1, 0])
        #expect(forgotten == ["$g1 highlight"])
        await fixture.release()
    }

    /// A room queued for deletion disappears from search while other rooms remain visible.
    @Test func forgottenRoomWaitingForDeletionLeavesTheReads() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.createRoom(Self.garden, members: [Self.alice])
        try await fixture.sync(Self.lounge, [Self.mention("$l1", from: Self.alice, at: 1_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.garden, [Self.mention("$g2", from: Self.alice, at: 2_000)], origin: LedgerOrigins.live())
        let before = try await fixture.searchWindow()

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in try ForgottenRooms.schedule(Self.garden, in: &txn) }
        let after = try await fixture.searchWindow()
        let stored = try await fixture.historyRows()

        // Assert
        #expect(before.eventIDs.map(\.rawValue) == ["$g2", "$l1"])
        #expect(after.eventIDs.map(\.rawValue) == ["$l1"])
        #expect(stored == ["$l1 highlight", "$g2 highlight"])
        await fixture.release()
    }

    /// The compaction's budget trim keeps the share of each kind the budget pays for, deleting the oldest first and at
    /// most the chunk's limit a chunk, and the suppressed rings beyond theirs; the default budget keeps what
    /// `notify.prune` keeps.
    @Test func storeLimitTrimKeepsEachKindsShareOldestFirst() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(
            Self.lounge,
            [
                Self.mention("$h1", from: Self.alice, at: 1_000), Self.plain("$n1", from: Self.alice, at: 1_100), Self.plain("$n2", from: Self.alice, at: 1_200),
                Self.plain("$n3", from: Self.alice, at: 1_300), Self.mention("$h2", from: Self.alice, at: 2_000), Self.mention("$h3", from: Self.alice, at: 3_000),
                Self.plain("$n4", from: Self.alice, at: 4_000), IgnoredRingLedgerTests.invite("$i1", call: "c1", invitee: Self.bob),
            ], origin: LedgerOrigins.live())
        let twoOfEachKind = try StoreBytes(1_600_000)

        // Act
        let atDefault = try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try LedgerCompaction.trimHistory(budget: .defaultBudget, limit: 500, in: &txn)
        }
        var deletedPerChunk: [Int] = []
        for limit in [2, 500, 500] {
            deletedPerChunk.append(
                try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
                    try LedgerCompaction.trimHistory(budget: twoOfEachKind, limit: limit, in: &txn)
                })
        }
        let stored = try await fixture.historyRows()
        let rings = try await fixture.ignoredRings()

        // Assert
        #expect(atDefault == 0)
        #expect(deletedPerChunk == [2, 2, 0])
        #expect(stored == ["$h2 highlight", "$h3 highlight", "$n3 notify", "$n4 notify"])
        #expect(rings.isEmpty)
        await fixture.release()
    }

    /// A budget pays for one record of each kind per 800,000 bytes and one suppressed ring per 2,000,000, never more
    /// than `notify.prune` keeps: the default 4 GB keeps exactly that, a thousandth of it a thousandth.
    @Test func retentionScalesWithTheStoreLimitUpToThePrunesCounts() throws {
        // Arrange
        let budgets = try [StoreBytes(8_000_000_000), StoreBytes.defaultBudget, StoreBytes(4_000_000), StoreBytes(799_999), StoreBytes(0)]

        // Act
        let retained = budgets.map { LedgerRetention.under($0) }

        // Assert
        #expect(retained.map(\.recordsPerKind) == [5_000, 5_000, 5, 0, 0])
        #expect(retained.map(\.ignoredRings) == [2_000, 2_000, 2, 0, 0])
        #expect(retained[1] == LedgerRetention.counted)
    }

    /// A server's ruleset holding the legacy `@room` body rule.
    static let legacyRoomRule: JSONValue = [
        "global": [
            "override": [
                [
                    "rule_id": ".m.rule.roomnotif", "default": true, "enabled": true,
                    "conditions": [
                        ["kind": "event_match", "key": "content.body", "pattern": "@room"], ["kind": "sender_notification_permission", "key": "room"],
                    ],
                    "actions": ["notify", ["set_tweak": "highlight"]],
                ]
            ]
        ]
    ]

    /// A room of version 11 created by alice whose power levels give `moderator` the power to notify the room.
    static func roomState(moderator: UserId) -> [TestEvent] {
        [
            TestEvent(
                id: try! EventId("$create"), sender: alice, type: "m.room.create", stateKey: "", content: ["room_version": "11"], age: 1_000, unsigned: []),
            TestEvent(
                id: try! EventId("$power"), sender: alice, type: "m.room.power_levels", stateKey: "",
                content: [
                    "users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(moderator.rawValue), value: 50)])), "users_default": 0,
                    "notifications": ["room": 50],
                ],
                age: 1_000, unsigned: []),
        ]
    }

    /// A message mentioning the user at `milliseconds`.
    static func mention(_ id: String, from sender: UserId, at milliseconds: Int64) -> TestEvent {
        var event = TestEvent.text(id, from: sender, "look", mentions: [LedgerFixture.me])
        event.originTimestamp = milliseconds
        return event
    }

    /// A plain message at `milliseconds`.
    static func plain(_ id: String, from sender: UserId, at milliseconds: Int64) -> TestEvent {
        var event = TestEvent.text(id, from: sender, "chatter")
        event.originTimestamp = milliseconds
        return event
    }
}

/// The history reads a test makes.
extension LedgerFixture {
    /// Every stored record as `event kind`: the highlight records, then the notify records, each oldest first.
    func historyRows() async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in
            try snapshot.query(TestHistoryQuery.all, NoBindings()).map { "\($0.event) \($0.kind == .highlight ? "highlight" : "notify")" }
        }
    }

    /// The retained records, including thread IDs kept after local event numbers are released.
    func highlights() async throws -> [StoredHistoryRecord] {
        try await read { snapshot throws(StoreFailure) in try NotificationHistory.highlights(in: snapshot) }
    }

    func searchWindow() async throws -> MentionHistoryWindow {
        try await read { snapshot throws(StoreFailure) in try NotificationHistory.searchHighlights(in: snapshot) }
    }
}

/// One stored record as a test reads it.
struct TestHistoryRow: Sendable, SQLRowDecodable {
    /// The event ID.
    let event: String
    /// The kind.
    let kind: HistoryKind

    /// Decodes `event_id, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.text(0)
        kind = try row.code(HistoryKind.self, 1)
    }
}

/// Reads every stored record.
enum TestHistoryQuery: StoreQuery, NotifyStatement {
    /// In the order of recording.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One record.
    typealias Row = TestHistoryRow

    /// The SQL.
    var sql: StaticString {
        "SELECT event_id, kind FROM notify_history ORDER BY kind, origin_ts, record_id"
    }
}

/// Deletes an event's row, as compaction's purge does before it releases the integer.
/// Deletes DC's `event` like the ledger's statements that read it.
enum TestEventRowDelete: NotifyStatement {
    /// By integer.
    case event

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM event WHERE event_nid = ?1" }
}
