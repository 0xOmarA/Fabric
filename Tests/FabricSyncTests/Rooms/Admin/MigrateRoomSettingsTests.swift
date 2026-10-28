import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// `sync.migrateRoomSettings` (DC 9.8) over a real store: what moves from an upgraded room to its successor, and
/// when.
@Suite(.scratchDirectory, .timeLimit(.minutes(2)))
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

    /// Whether the migration `intent` has looked at the store and found the successor not joined.
    func isWaitingForSuccessor(_ intent: IntentID) async throws -> Bool {
        let lookup = try await read { snapshot throws(StoreFailure) in
            try IntentRecords.payload(of: intent, as: MigrateRoomSettingsKind.self, in: snapshot)
        }
        guard case .found(let payload) = lookup, case .waiting = payload.stage else {
            return false
        }
        return true
    }
}

/// What the waiting test saw and did, shared with the engine's condition closure.
final class WaitRecord: Sendable {
    /// The phase and the edits pending before the join.
    private let state = Mutex(WaitState())

    /// Where the test is.
    var phase: WaitPhase {
        state.withLock { $0.phase }
    }

    /// The edits that were pending before the join.
    var editsBeforeJoin: [SharedDocumentEdit] {
        state.withLock { $0.editsBeforeJoin }
    }

    /// Notes that the intent was submitted while `subscribers` listened to the feed.
    func started(subscribers: Int, intent: IntentID) {
        state.withLock { $0.phase = .submitted(subscribers: subscribers, intent: intent) }
    }

    /// Notes the edits pending just before the join.
    func setEditsBeforeJoin(_ edits: [SharedDocumentEdit]) {
        state.withLock { $0.editsBeforeJoin = edits }
    }

    /// Notes that the successor was joined.
    func markJoined(_ intent: IntentID) {
        state.withLock { $0.phase = .joined(intent: intent) }
    }
}

/// Where the waiting test is.
enum WaitPhase: Sendable {
    /// Nothing submitted yet.
    case starting
    /// The intent was submitted while this many subscribers listened to the feed.
    case submitted(subscribers: Int, intent: IntentID)
    /// The successor was joined.
    case joined(intent: IntentID)
}

/// The waiting test's observations.
private struct WaitState: Sendable {
    /// Where the test is.
    var phase = WaitPhase.starting
    /// The edits pending before the join.
    var editsBeforeJoin: [SharedDocumentEdit] = []
}
