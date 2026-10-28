import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN 1.7.6: a silent waiting catch-up candidate whose clear event notifies after its response was ranked joins its
/// room's summary, except that a highlight takes an individual slot while its episode is open and has budget.
@Suite(.scratchDirectory)
struct LateCatchUpDecryptionTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The third member, so the room is a group.
    static let bob = try! UserId("@bob:example.org")
    /// The overnight encrypted room.
    static let room = try! RoomId("!overnight:example.org")
    /// Two hours in milliseconds: catch-up, young enough for an individual slot.
    static let twoHours: Int64 = 2 * 60 * 60 * 1_000

    /// Rules with `.m.rule.encrypted` off (the user chose mentions only for encrypted groups), so an undecryptable
    /// group message waits silently for its key.
    static let mentionsOnlyEncrypted: JSONValue = [
        "global": [
            "underride": [
                [
                    "rule_id": ".m.rule.encrypted", "default": true, "enabled": false,
                    "conditions": [["kind": "event_match", "key": "type", "pattern": "m.room.encrypted"]], "actions": ["notify"],
                ]
            ]
        ]
    ]

    /// The clear content of a message that mentions the user.
    static let mention: JSONValue = ["msgtype": "m.text", "body": "are you there?", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]

    /// A fixture with the mentions-only rules and the group room.
    static func prepared() async throws -> LedgerFixture {
        let fixture = try await LedgerFixture.make()
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, mentionsOnlyEncrypted.encoded(), effect: .changes([.pushRules: [.account]]))
        }
        try await fixture.createRoom(room, members: [alice, bob])
        return fixture
    }

    /// The presented row of `event`, if any.
    static func presentedRow(_ fixture: LedgerFixture, of event: EventId) async throws -> PresentedNotification? {
        let nid = try await fixture.eventNid(event)
        return try await fixture.presented().first { row in
            guard case .event(_, let found)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return found == nid
        }
    }

    /// A limited catch-up response leaves gap work, so its episode stays open after the final segment; the mention
    /// that decrypts afterwards is presented individually with highlight relevance and is not counted in a summary.
    @Test func lateDecryptedMentionTakesAnIndividualSlotWhileItsEpisodeIsOpen() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await fixture.sync(Self.room, [.encrypted("$late", from: Self.alice, age: Self.twoHours)], limited: true, origin: LedgerOrigins.catchUp())
        let waiting = try await fixture.candidate(Self.room, try EventId("$late"))
        let episodes = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }

        // Act
        try await fixture.decrypt(Self.room, try EventId("$late"), type: "m.room.message", content: Self.mention)
        let decided = try await fixture.candidate(Self.room, try EventId("$late"))
        let presented = try await Self.presentedRow(fixture, of: try EventId("$late"))
        let summary = try await fixture.summary(Self.room)
        let after = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }

        // Assert
        #expect(waiting?.state == .awaitingDecryption)
        #expect(episodes.count == 1)
        #expect(decided?.state == .shown(.individual))
        #expect(presented?.row.state == .pending)
        #expect(presented?.request?.relevance == .highlight)
        #expect(summary == nil)
        #expect(after.map(\.individualUsed) == [1])
        await fixture.release()
    }

    /// A response without a gap ends its episode at its final segment; the mention that decrypts afterwards joins
    /// the room's summary as a highlight and gets no individual notification.
    @Test func lateDecryptedMentionJoinsTheSummaryOnceItsEpisodeEnded() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await fixture.sync(Self.room, [.encrypted("$late", from: Self.alice, age: Self.twoHours)], origin: LedgerOrigins.catchUp())
        let episodes = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }

        // Act
        try await fixture.decrypt(Self.room, try EventId("$late"), type: "m.room.message", content: Self.mention)
        let decided = try await fixture.candidate(Self.room, try EventId("$late"))
        let presented = try await Self.presentedRow(fixture, of: try EventId("$late"))
        let summary = try await fixture.summary(Self.room)

        // Assert
        #expect(episodes.isEmpty)
        #expect(decided?.state == .summarised)
        #expect(presented == nil)
        #expect(summary?.counted == 1)
        #expect(summary?.highlights == 1)
        await fixture.release()
    }

    /// An open episode whose room already holds its 3 individual grants has no budget for the room: the mention that
    /// decrypts afterwards joins the summary.
    @Test func lateDecryptedMentionJoinsTheSummaryWhenTheRoomAllowanceIsSpent() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let clear = (0..<3).map { TestEvent.text("$m\($0)", from: Self.alice, "ping \($0)", age: Self.twoHours, mentions: [LedgerFixture.me]) }
        let events = [TestEvent.encrypted("$late", from: Self.alice, age: Self.twoHours)] + clear
        try await fixture.sync(Self.room, events, limited: true, origin: LedgerOrigins.catchUp())
        let granted = try await fixture.candidates(Self.room).filter { $0.state == .shown(.individual) }.count

        // Act
        try await fixture.decrypt(Self.room, try EventId("$late"), type: "m.room.message", content: Self.mention)
        let decided = try await fixture.candidate(Self.room, try EventId("$late"))
        let presented = try await Self.presentedRow(fixture, of: try EventId("$late"))
        let summary = try await fixture.summary(Self.room)

        // Assert
        #expect(granted == 3)
        #expect(decided?.state == .summarised)
        #expect(presented == nil)
        #expect(summary?.counted == 1)
        #expect(summary?.highlights == 1)
        await fixture.release()
    }
}
