import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The stored, bounded history of highlight and notify decisions (PN 1.7.1 `notify_history`, CR-W7-19; owner decision
/// 16, answer 17): every decision that notifies for a readable message is recorded with its kind whatever became of
/// its notification, it outlives the pruned notification, and the Mentions list's reads return the highlight records
/// only, newest first, narrowed to a set of rooms, leaving out redacted messages.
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
    /// The third room.
    static let attic = try! RoomId("!attic:example.org")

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
        let highlights = try await fixture.highlights(.every)

        // Assert
        #expect(stored == ["$mention highlight", "$plain notify"])
        #expect(highlights.map(\.event.rawValue) == ["$mention"])
        #expect(highlights.first?.room == Self.lounge)
        #expect(highlights.first?.thread == .main)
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
        let highlights = try await fixture.highlights(.every)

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
        let highlights = try await fixture.highlights(.every)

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

    /// The highlight read is newest first by the event's time, pages from a cursor, and narrows to a set of rooms.
    @Test func highlightsAreNewestFirstPagedAndNarrowedToRooms() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.createRoom(Self.garden, members: [Self.bob])
        try await fixture.sync(Self.lounge, [Self.mention("$a1", from: Self.alice, at: 1_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.garden, [Self.mention("$b2", from: Self.bob, at: 2_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.lounge, [Self.mention("$a3", from: Self.alice, at: 3_000)], origin: LedgerOrigins.live())

        // Act
        let first = try await fixture.highlights(.every, limit: 2)
        let second = try await fixture.highlights(.every, limit: 2, after: first.last?.cursor)
        let garden = try await fixture.highlights(.only([Self.garden]))
        let unknown = try await fixture.highlights(.only([Self.attic]))

        // Assert
        #expect(first.map(\.event.rawValue) == ["$a3", "$b2"])
        #expect(first.map(\.time.milliseconds) == [3_000, 2_000])
        #expect(second.map(\.event.rawValue) == ["$a1"])
        #expect(garden.map(\.event.rawValue) == ["$b2"])
        #expect(unknown.isEmpty)
        await fixture.release()
    }

    /// The conversations with highlights come newest highlight first, at most the limit, and a room with notify
    /// records only is not one of them.
    @Test func conversationsWithHighlightsAreNewestFirstAndLimited() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.createRoom(Self.garden, members: [Self.alice, Self.bob])
        try await fixture.createRoom(Self.attic, members: [Self.alice, Self.bob])
        try await fixture.sync(Self.lounge, [Self.mention("$l1", from: Self.alice, at: 1_000), Self.mention("$l4", from: Self.bob, at: 4_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.garden, [Self.mention("$g2", from: Self.alice, at: 2_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.attic, [Self.plain("$p5", from: Self.alice, at: 5_000)], origin: LedgerOrigins.live())

        // Act
        let all = try await fixture.conversations(limit: 5)
        let one = try await fixture.conversations(limit: 1)

        // Assert
        #expect(all.map(\.room) == [Self.lounge, Self.garden])
        #expect(all.map(\.latest.milliseconds) == [4_000, 2_000])
        #expect(one.map(\.room) == [Self.lounge])
        await fixture.release()
    }

    /// A mention redacted since it was recorded leaves the highlight read and the conversations.
    @Test func redactedMentionLeavesTheReads() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.sync(Self.lounge, [.text("$m1", from: Self.alice, "look", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let before = try await fixture.highlights(.every)

        // Act
        try await fixture.redact(Self.lounge, try EventId("$m1"))
        let highlights = try await fixture.highlights(.every)
        let conversations = try await fixture.conversations(limit: 5)

        // Assert
        #expect(before.count == 1)
        #expect(highlights.isEmpty)
        #expect(conversations.isEmpty)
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
    /// the integers of the mention and of its thread root, and the Mentions list still names and opens the message in
    /// its thread.
    @Test func evictedMentionStillOpensAfterItsIntegersAreReleased() async throws {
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
            let named = try LedgerEvictionParticipant().referencedIntegers(among: [root, reply], room: room, in: txn)
            for event in [root, reply] where !named.contains(event) {
                try txn.execute(TestEventRowDelete.event, event, effect: .bookkeeping)
                try txn.releaseEventReference(event)
            }
            return named
        }
        let released = [try await fixture.eventNid(try EventId("$root")), try await fixture.eventNid(try EventId("$reply"))]
        let highlights = try await fixture.highlights(.every)

        // Assert
        #expect(try await fixture.candidates(Self.lounge).isEmpty)
        #expect(named.isEmpty)
        #expect(released == [nil, nil])
        #expect(highlights.map(\.event.rawValue) == ["$reply"])
        #expect(highlights.first?.room == Self.lounge)
        #expect(highlights.first?.thread == .thread(root: try EventId("$root")))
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

    /// A forgotten room's deleted events lose their suppressed rings with them, while its history records, those of
    /// messages evicted before included, go apart, at most the chunk's limit at a time, until none is left; another
    /// room's stay, and an evicted event keeps its record.
    @Test func forgottenRoomLosesItsRecordsAtMostTheLimitAChunkAndEvictionKeepsThem() async throws {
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
        let participant = LedgerEvictionParticipant()
        let chunk = ForgottenRoomChunk(room: Self.lounge, roomNid: room, limit: 2)

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try participant.eventsDeleted(EventDeletion(room: Self.lounge, roomNid: room, events: events, cause: .eviction), in: &txn)
        }
        let evicted = try await fixture.historyRows()
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try participant.eventsDeleted(EventDeletion(room: Self.lounge, roomNid: room, events: events, cause: .forgottenRoom), in: &txn)
        }
        let afterEvents = try await fixture.historyRows()
        let ringsAfter = try await fixture.ignoredRings()
        var deletedPerChunk: [Int] = []
        for _ in 0..<3 {
            deletedPerChunk.append(
                try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in try participant.forgottenRoomRowsDeleted(chunk, in: &txn) })
        }
        let forgotten = try await fixture.historyRows()

        // Assert
        #expect(ringsBefore == ["$i1": .notForMe])
        #expect(evicted == ["$m0 highlight", "$g1 highlight", "$m1 highlight", "$p1 notify"])
        #expect(afterEvents == evicted)
        #expect(ringsAfter.isEmpty)
        #expect(deletedPerChunk == [2, 1, 0])
        #expect(forgotten == ["$g1 highlight"])
        await fixture.release()
    }

    /// While a forgotten room waits for its deletion (its compaction mark is stored), its records are left out of the
    /// highlight reads and the conversations, every room's and the narrowed ones alike, and another room's stay.
    @Test func forgottenRoomWaitingForDeletionLeavesTheReads() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice])
        try await fixture.createRoom(Self.garden, members: [Self.alice])
        try await fixture.sync(Self.lounge, [Self.mention("$l1", from: Self.alice, at: 1_000)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.garden, [Self.mention("$g2", from: Self.alice, at: 2_000)], origin: LedgerOrigins.live())
        let before = try await fixture.conversations(limit: 5)

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in try ForgottenRooms.schedule(Self.garden, in: &txn) }
        let every = try await fixture.highlights(.every)
        let narrowed = try await fixture.highlights(.only([Self.lounge, Self.garden]))
        let conversations = try await fixture.conversations(limit: 5)
        let stored = try await fixture.historyRows()

        // Assert
        #expect(before.map(\.room) == [Self.garden, Self.lounge])
        #expect(every.map(\.event.rawValue) == ["$l1"])
        #expect(narrowed.map(\.event.rawValue) == ["$l1"])
        #expect(conversations.map(\.room) == [Self.lounge])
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
        let participant = LedgerEvictionParticipant()
        let twoOfEachKind = try StoreBytes(1_600_000)

        // Act
        let atDefault = try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try participant.budgetTrimmed(BudgetTrimChunk(budget: .defaultBudget, limit: 500), in: &txn)
        }
        var deletedPerChunk: [Int] = []
        for limit in [2, 500, 500] {
            deletedPerChunk.append(
                try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
                    try participant.budgetTrimmed(BudgetTrimChunk(budget: twoOfEachKind, limit: limit), in: &txn)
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

    /// The highlight records of `rooms`, one page.
    func highlights(_ rooms: HistoryRooms, limit: Int = 50, after cursor: HistoryCursor? = nil) async throws -> [HistoryRecord] {
        let page = HistoryPage(limit: try PageLimit(limit), after: cursor)
        return try await read { snapshot throws(StoreFailure) in try NotificationHistory.highlights(rooms, page: page, in: snapshot) }
    }

    /// The conversations with highlights.
    func conversations(limit: Int) async throws -> [HistoryConversation] {
        let limit = try PageLimit(limit)
        return try await read { snapshot throws(StoreFailure) in try NotificationHistory.conversationsWithHighlights(limit: limit, in: snapshot) }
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
enum TestHistoryQuery: StoreQuery {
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
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes an event's row, as compaction's purge does before it releases the integer.
enum TestEventRowDelete: StoreStatement {
    /// By integer.
    case event

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM event WHERE event_nid = ?1" }
    /// `notify`, deleting DC's `event` like the ledger's statements that read it.
    var module: SchemaModuleID { .notify }
}
