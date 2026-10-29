import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Mentions that arrive in a catch-up (the app was closed, the common case) land in the decision history (PN 1.7.1
/// `notify_history`, CR-W7-19) wherever the ledger decides them: in the response's ranking, in a re-evaluation after a
/// later decryption, and after their candidate closed while still undecryptable; a mention too old to notify is
/// recorded as well, since the history records the decision before age decides the notification.
@Suite(.scratchDirectory)
struct CatchUpHistoryTests {
    /// A member.
    static let alice = try! UserId("@alice:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// The room, with three members so no one-to-one rule applies.
    static let lounge = try! RoomId("!lounge:example.org")
    /// More than the catch-up policy's 24-hour notify age.
    static let eightDays: Int64 = 8 * 24 * 60 * 60 * 1_000
    /// Two hours: a catch-up arrival young enough to notify.
    static let twoHours: Int64 = 2 * 60 * 60 * 1_000

    /// `@room` mentions in a room whose power levels are not loaded yet are undetermined, so a partial segment leaves
    /// them pending without a decision; the final segment's ranking decides them by their provisional highlight, and
    /// records the fresh one and the one too old to notify, beside the final segment's plain message.
    @Test func mentionsDecidedByTheResponseRankingAreRecordedTooOldOnesToo() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(
            Self.lounge, [Self.roomMention("$stale", age: Self.eightDays, at: 1_000), Self.roomMention("$fresh", age: Self.twoHours, at: 2_000)],
            origin: LedgerOrigins.catchUp(.partial(index: 0), since: "r1"))
        let pending = try await fixture.historyRows()
        let waiting = try await fixture.candidate(Self.lounge, try EventId("$fresh"))

        // Act
        try await fixture.sync(
            Self.lounge, [.text("$after", from: Self.bob, "later", age: Self.twoHours)], origin: LedgerOrigins.catchUp(.final(index: 1), since: "r1"))
        let stored = try await fixture.historyRows()
        let stale = try await fixture.candidate(Self.lounge, try EventId("$stale"))

        // Assert
        #expect(pending.isEmpty)
        #expect(waiting?.state == .pendingCatchUp)
        #expect(stored == ["$stale highlight", "$fresh highlight", "$after notify"])
        #expect(stale?.state == .suppressed(.tooOld))
        await fixture.release()
    }

    /// With the encrypted-message rule off, the envelopes of a catch-up response are silent and wait for their keys;
    /// once decrypted, the mentions are recorded, the one too old to notify as well.
    @Test func mentionsDecryptedAfterTheirResponseAreRecordedTooOldOnesToo() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, Self.encryptedRuleOff.encoded(), effect: .changes([.pushRules: [.account]]))
        }
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(
            Self.lounge, [Self.encrypted("$stale", age: Self.eightDays, at: 1_000), Self.encrypted("$fresh", age: Self.twoHours, at: 2_000)],
            origin: LedgerOrigins.catchUp())
        let waiting = try await fixture.candidate(Self.lounge, try EventId("$fresh"))

        // Act
        try await fixture.decrypt(Self.lounge, try EventId("$stale"), type: "m.room.message", content: Self.mention)
        try await fixture.decrypt(Self.lounge, try EventId("$fresh"), type: "m.room.message", content: Self.mention)
        let stored = try await fixture.historyRows()
        let stale = try await fixture.candidate(Self.lounge, try EventId("$stale"))

        // Assert
        #expect(waiting?.state == .awaitingDecryption)
        #expect(stored == ["$stale highlight", "$fresh highlight"])
        #expect(stale?.state == .suppressed(.tooOld))
        await fixture.release()
    }

    /// Envelopes that notify are decided while undecryptable: one shown in the response's ranking, one too old, one
    /// read by the user's later message. Each is recorded once it decrypts to a mention, though only the shown one's
    /// candidate is still open.
    @Test func undecryptableCatchUpMentionsAreRecordedOnceDecrypted() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        try await fixture.sync(
            Self.lounge, [Self.encrypted("$read", age: Self.twoHours, at: 2_000), .text("$own", from: LedgerFixture.me, "seen")],
            origin: LedgerOrigins.catchUp(since: "r1"))
        try await fixture.sync(
            Self.lounge, [Self.encrypted("$stale", age: Self.eightDays, at: 1_000), Self.encrypted("$shown", age: Self.twoHours, at: 3_000)],
            origin: LedgerOrigins.catchUp(since: "r2"))
        let before = try await fixture.historyRows()
        let states = [
            try await fixture.candidate(Self.lounge, try EventId("$stale"))?.state, try await fixture.candidate(Self.lounge, try EventId("$read"))?.state,
            try await fixture.candidate(Self.lounge, try EventId("$shown"))?.state,
        ]

        // Act
        for event in ["$stale", "$read", "$shown"] {
            try await fixture.decrypt(Self.lounge, try EventId(event), type: "m.room.message", content: Self.mention)
        }
        let stored = try await fixture.historyRows()

        // Assert
        #expect(before.isEmpty)
        #expect(states == [.suppressed(.tooOld), .suppressed(.readBeforeShown), .placeholderShown])
        #expect(stored == ["$stale highlight", "$read highlight", "$shown highlight"])
        await fixture.release()
    }

    /// A catch-up response of five envelopes in one room presents three placeholders (the room's allowance) and
    /// summarises the rest; every one is recorded once it decrypts to a mention, the summarised ones included.
    @Test func mentionsSummarisedWhileUndecryptableAreRecordedOnceDecrypted() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.lounge, members: [Self.alice, Self.bob])
        let ids = (0..<5).map { "$s\($0)" }
        try await fixture.sync(
            Self.lounge, ids.enumerated().map { Self.encrypted($0.element, age: Self.twoHours, at: Int64($0.offset + 1) * 1_000) },
            origin: LedgerOrigins.catchUp())
        var states: [CandidateState?] = []
        for id in ids {
            states.append(try await fixture.candidate(Self.lounge, try EventId(id))?.state)
        }

        // Act
        for id in ids {
            try await fixture.decrypt(Self.lounge, try EventId(id), type: "m.room.message", content: Self.mention)
        }
        let stored = try await fixture.historyRows()

        // Assert
        #expect(states.filter { $0 == .placeholderShown }.count == 3)
        #expect(states.filter { $0 == .summarised }.count == 2)
        #expect(stored == ids.map { "\($0) highlight" })
        await fixture.release()
    }

    /// The decrypted content of a mention of the user.
    static let mention: JSONValue = ["msgtype": "m.text", "body": "psst", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]

    /// A ruleset whose encrypted-message rule is off, so an envelope in a group notifies no one.
    static let encryptedRuleOff: JSONValue = [
        "global": [
            "underride": [
                [
                    "rule_id": ".m.rule.encrypted", "default": true, "enabled": false,
                    "conditions": [["kind": "event_match", "key": "type", "pattern": "m.room.encrypted"]], "actions": ["notify"],
                ]
            ]
        ]
    ]

    /// A clear `@room` mention from alice with its age and its `origin_server_ts`.
    static func roomMention(_ id: String, age: Int64, at milliseconds: Int64) -> TestEvent {
        var event = TestEvent.event(
            id, from: alice, type: "m.room.message", content: ["msgtype": "m.text", "body": "@room lunch", "m.mentions": ["room": true]], age: age)
        event.originTimestamp = milliseconds
        return event
    }

    /// An encrypted event from alice with its age and its `origin_server_ts`.
    static func encrypted(_ id: String, age: Int64, at milliseconds: Int64) -> TestEvent {
        var event = TestEvent.encrypted(id, from: alice, age: age)
        event.originTimestamp = milliseconds
        return event
    }
}
