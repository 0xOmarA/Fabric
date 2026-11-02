import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `sync.migrateRoomSettings` (DC 9.8) over a real store: what moves from an upgraded room to its successor, and
/// when. The engines run on the harness's manual clock, so the wait for the join ends either at the commit that shows
/// it or when the test moves the clock past the wait's bound, never by real time.
@Suite(.scratchDirectory)
struct MigrateRoomSettingsTests {
    /// The old room.
    private static let old = AdminHarness.room
    /// The new room.
    private static let new = AdminHarness.other
    /// A user the account has a direct chat with.
    private static let bob = try! UserId("@bob:example.org")

    /// The old room's push rules: a muting override rule and a disabled room rule named by its ID, a default rule
    /// that is not the user's, and an unrelated rule of another room.
    private static let pushRules = """
        {"global":{"override":[
          {"rule_id":"!admin:example.org","default":false,"enabled":true,
           "conditions":[{"kind":"event_match","key":"room_id","pattern":"!admin:example.org"}],"actions":[]},
          {"rule_id":".m.rule.master","default":true,"enabled":false,"conditions":[],"actions":["dont_notify"]},
          {"rule_id":"!elsewhere:example.org","default":false,"enabled":true,
           "conditions":[{"kind":"event_match","key":"room_id","pattern":"!elsewhere:example.org"}],"actions":[]}],
         "room":[{"rule_id":"!admin:example.org","default":false,"enabled":false,"actions":["notify"]}],
         "content":[],"sender":[],"underride":[]}}
        """

    /// With the successor joined, every setting of the old room is queued as a shared-document edit of the successor
    /// and the intent ends: both tags with their orders, the override rule with its condition aimed at the new ID, the
    /// room rule and its disabled state, and the direct chat entry. Nothing of the other room's rule or the default
    /// rule moves. The edits' own requests never get an answer, so the edits stay pending to be read.
    @Test func joinedSuccessorGetsTagsRulesAndDirectEntryQueuedAsEdits() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.hangUnscripted()
        try await harness.join(Self.old)
        try await harness.join(Self.new)
        try await harness.setRoomAccountData(Self.old, type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.25},"u.work":{}}}"#)
        try await harness.setGlobalAccountData(type: "m.push_rules", content: Self.pushRules)
        try await harness.setDirectEntry(user: Self.bob, room: Self.old)
        let intent = try await harness.submit(MigrateRoomSettingsCommand(predecessor: Self.old, successor: Self.new))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)
        let tags = try await harness.pending(.roomTags(Self.new))
        let overrideRule = try await harness.pending(.pushRule(.override, SharedDocumentKey.RuleID(Self.new.rawValue)))
        let roomRule = try await harness.pending(.pushRule(.room, SharedDocumentKey.RuleID(Self.new.rawValue)))
        let direct = try await harness.pending(.globalAccountData(try EventType("m.direct")))
        let elsewhere = try await harness.pending(.pushRule(.override, SharedDocumentKey.RuleID("!elsewhere:example.org")))
        let master = try await harness.pending(.pushRule(.override, SharedDocumentKey.RuleID(".m.rule.master")))

        // Assert
        #expect(state == nil)
        #expect(
            tags == [
                .roomTags(Self.new, .add(.favourite, try TagOrder(try JSONNumber("0.25")))),
                .roomTags(Self.new, .add(TagName(wireValue: "u.work"), nil)),
            ])
        let retargeted: JSONValue = ["kind": "event_match", "key": "room_id", "pattern": .string(Self.new.rawValue)]
        #expect(
            overrideRule == [
                .pushRule(
                    PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID(Self.new.rawValue)),
                    .add(PushRuleBody(actions: [], conditions: [retargeted], pattern: nil), .unspecified))
            ])
        #expect(
            roomRule == [
                .pushRule(
                    PushRuleTarget(kind: .room, rule: SharedDocumentKey.RuleID(Self.new.rawValue)),
                    .add(PushRuleBody(actions: ["notify"], conditions: nil, pattern: nil), .unspecified)),
                .pushRule(PushRuleTarget(kind: .room, rule: SharedDocumentKey.RuleID(Self.new.rawValue)), .setEnabled(.disabled)),
            ])
        #expect(direct == [.direct(.add(Self.bob, Self.new))])
        #expect(elsewhere.isEmpty)
        #expect(master.isEmpty)
    }

    /// While the user has not joined the successor nothing is queued and the intent waits, subscribed to the store's
    /// change feed, for at most the wait's bound per look. A join commit ends the wait at once: the edit is queued at
    /// that commit with the clock exactly where the test left it and no timer left behind, whether no bound or two
    /// bounds passed first. Without a join the intent gives up exactly when the bound before its last look ends (a
    /// wait before each of the three looks and before the look that finds none left: 4 × 300 s): still live a
    /// nanosecond earlier, then failed `gaveUp` with nothing queued.
    @Test(arguments: SuccessorArrival.allCases)
    func migrationRunsAtTheJoinCommitAndGivesUpAfterExactlyTheBound(_ arrival: SuccessorArrival) async throws {
        // Arrange
        let wait = SuccessorWait(bound: .seconds(300), looks: 3)
        let harness = try await AdminHarness.make(successorWait: wait)
        harness.server.hangUnscripted()
        try await harness.join(Self.old)
        try await harness.setRoomAccountData(Self.old, type: "m.tag", content: #"{"tags":{"m.lowpriority":{}}}"#)
        let intent = try await harness.submit(MigrateRoomSettingsCommand(predecessor: Self.old, successor: Self.new))
        let engine = try await harness.startEngine()
        let firstWait = harness.time.nextDeadline
        let editsWhileWaiting = try await harness.pending(.roomTags(Self.new))

        // Act
        let liveBeforeTheEnd: IntentState?
        switch arrival {
        case .joinBeforeAnyBound, .joinAfterTwoBounds:
            await harness.time.advance(by: wait.bound * arrival.boundsBeforeTheEnd)
            liveBeforeTheEnd = try await harness.state(of: intent)
            try await harness.join(Self.new)
            await harness.time.settle()
        case .neverJoin:
            await harness.time.advance(by: wait.bound * arrival.boundsBeforeTheEnd - .nanoseconds(1))
            liveBeforeTheEnd = try await harness.state(of: intent)
            await harness.time.advance(by: .nanoseconds(1))
        }
        let elapsed = harness.time.continuous.now.offset
        let state = try await harness.state(of: intent)
        let lookup = try await harness.intent(intent)
        let edits = try await harness.pending(.roomTags(Self.new))
        let sleepers = harness.time.sleeperCount
        await engine.stop()

        // Assert
        #expect(firstWait?.after == wait.bound)
        #expect(editsWhileWaiting.isEmpty)
        #expect(liveBeforeTheEnd == .pending)
        #expect(elapsed == wait.bound * arrival.boundsBeforeTheEnd)
        #expect(sleepers == 0)
        switch arrival {
        case .joinBeforeAnyBound, .joinAfterTwoBounds:
            #expect(state == nil)
            #expect(edits == [.roomTags(Self.new, .add(.lowPriority, nil))])
        case .neverJoin:
            guard case .found(let header) = lookup else {
                Issue.record("the failed migration should still be listed: \(lookup)")
                return
            }
            #expect(header.state == .failed)
            #expect(header.terminalReason == .known(.gaveUp))
            #expect(edits.isEmpty)
        }
    }

    /// A user banned from the successor can never run the migration: the intent fails at once, without waiting on the
    /// clock for a join (no timer is ever left), and queues nothing.
    @Test func bannedFromTheSuccessorFailsTheMigrationWithoutWaiting() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.hangUnscripted()
        try await harness.join(Self.old)
        try await harness.join(Self.new)
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: AdminHarness.me).applyOwnMembership(.banned, room: Self.new, in: &txn)
        }
        let intent = try await harness.submit(MigrateRoomSettingsCommand(predecessor: Self.old, successor: Self.new))

        // Act
        let engine = try await harness.startEngine()
        let lookup = try await harness.intent(intent)
        let sleepers = harness.time.sleeperCount
        await engine.stop()
        let edits = try await harness.pending(.roomTags(Self.new))

        // Assert
        guard case .found(let header) = lookup else {
            Issue.record("the failed migration should still be listed: \(lookup)")
            return
        }
        #expect(header.state == .failed)
        #expect(header.terminalReason == .known(.gaveUp))
        #expect(sleepers == 0)
        #expect(harness.time.continuous.now.offset == .zero)
        #expect(edits.isEmpty)
    }

    /// Each look that finds the join missing is counted in the payload, so the count survives a restart: after the
    /// first look two of the three looks are left, then one, then none, and a further look gives up.
    @Test func eachLookWithoutAJoinUsesOneOfTheLooksTheWaitAllows() throws {
        // Arrange
        let wait = SuccessorWait(bound: .seconds(1), looks: 3)
        let fresh = MigrateRoomSettingsPayload(predecessor: Self.old, successor: Self.new, stage: .fresh)
        let commit = try CommitSeq(7)

        // Act
        let first = fresh.looking(within: wait, at: commit)
        let second = first?.looking(within: wait, at: commit)
        let third = second?.looking(within: wait, at: commit)
        let fourth = third?.looking(within: wait, at: commit)

        // Assert
        #expect(first?.stage == .waiting(since: commit, looksLeft: 2))
        #expect(second?.stage == .waiting(since: commit, looksLeft: 1))
        #expect(third?.stage == .waiting(since: commit, looksLeft: 0))
        #expect(fourth == nil)
    }

    /// A waiting payload keeps its looks across the JSON form the store persists, and a fresh one keeps its
    /// absence of a wait.
    @Test func payloadKeepsTheLooksLeftThroughItsJsonForm() throws {
        // Arrange
        let waiting = MigrateRoomSettingsPayload(predecessor: Self.old, successor: Self.new, stage: .waiting(since: try CommitSeq(9), looksLeft: 41))
        let fresh = MigrateRoomSettingsPayload(predecessor: Self.old, successor: Self.new, stage: .fresh)

        // Act
        let decodedWaiting = try MigrateRoomSettingsPayload(json: JSONDocument.parse(waiting.jsonValue().encoded()).root)
        let decodedFresh = try MigrateRoomSettingsPayload(json: JSONDocument.parse(fresh.jsonValue().encoded()).root)

        // Assert
        #expect(decodedWaiting == waiting)
        #expect(decodedFresh == fresh)
    }

    /// Submitting the same pair twice while the first is live queues one migration.
    @Test func samePairIsMigratedByOneIntent() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(Self.old)

        // Act
        let first = try await harness.submit(MigrateRoomSettingsCommand(predecessor: Self.old, successor: Self.new))
        let second = try await harness.submit(MigrateRoomSettingsCommand(predecessor: Self.old, successor: Self.new))
        let intents = try await harness.intents()

        // Assert
        #expect(first != second)
        #expect(intents.filter { $0.hasPrefix("sync.migrateRoomSettings:") }.count == 1)
    }
}

/// What the migration tests read of the store.
extension AdminHarness {
    /// The pending edits of one document.
    func pending(_ key: SharedDocumentKey) async throws -> [SharedDocumentEdit] {
        try await read { snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: key, in: snapshot) }
    }
}

/// When the successor's join arrives in the timing test: before the wait's bound first expires, after two bounds, or
/// never.
enum SuccessorArrival: CaseIterable, Sendable, CustomTestStringConvertible {
    /// The join commits while the first wait runs.
    case joinBeforeAnyBound
    /// Two bounds expire (two looks find nothing), then the join commits.
    case joinAfterTwoBounds
    /// No join comes.
    case neverJoin

    /// The bounds that pass before the join, or before the migration gives up.
    var boundsBeforeTheEnd: Int {
        switch self {
        case .joinBeforeAnyBound: 0
        case .joinAfterTwoBounds: 2
        case .neverJoin: 4
        }
    }

    /// The case's name in test output.
    var testDescription: String {
        switch self {
        case .joinBeforeAnyBound: "join before any bound"
        case .joinAfterTwoBounds: "join after two bounds"
        case .neverJoin: "never join"
        }
    }
}
