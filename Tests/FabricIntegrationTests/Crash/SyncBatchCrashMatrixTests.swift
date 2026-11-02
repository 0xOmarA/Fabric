import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// BB-A4 in process (docs/architecture/00-backbone.md 11, BB-A4; docs/TESTING.md rule 5): one sync batch, killed at
/// every boundary it reaches, once and again in recovery, is applied atomically. The batch carries bob's room keys
/// over Olm, his topic change and three messages each in a new Megolm session, a known room's new members applied in
/// state parts, and a newly joined room applied in state parts (`SyncBatchScript`); the owner applies it with DC's
/// projections, the notification ledger and the poster, then runs one reconciler pass.
@Suite(.scratchDirectory)
struct SyncBatchCrashMatrixTests {
    /// For each stretch of the operation between two commits, the matrix kills the batch's owner at every boundary of
    /// the stretch, and again at the successor's first boundary of the same name; the dry runs list every boundary of
    /// the operation, the same in every case: each named sync point at each occurrence, each commit, the pass's points.
    /// Every successor converges on the batch's `next_batch`; each message is decrypted once and placed once, and
    /// presented by one add with nothing added twice; the encrypted room holds the new topic; the members room its
    /// five members and its member coverage restored after the parts; the joined room its 20-event timeline and its
    /// three members, the account joined. A kill before the final unit committed leaves the stored position at the
    /// batch's `since`, a kill after it at its `next_batch`.
    @Test(arguments: SyncBatchStretch.all)
    func syncBatchMatrixHoldsAtEveryBoundaryAndDoubleKill(of stretch: SyncBatchStretch) async throws {
        // Arrange
        let scenario = SyncBatchScenario()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario, killing: .positions(stretch.positions)) { step, observation in
            SyncBatchOracle.violations(of: observation, after: step)
        }

        // Assert
        let killedOnce = report.cases.compactMap { step -> String? in
            guard case .killed(let boundary) = step else {
                return nil
            }
            return boundary.text
        }
        let killedTwice = report.cases.compactMap { step -> String? in
            guard case .killedTwice(let boundary, _) = step else {
                return nil
            }
            return boundary.text
        }
        let finalCommit = try #require(SyncBatchOracle.boundaries.firstIndex(of: SyncBatchOracle.finalUnitCommit))
        let beforeFinal = stretch.positions.filter { $0 < finalCommit }.map { SyncBatchOracle.boundaries[$0] }
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.map(\.text) == SyncBatchOracle.boundaries)
        #expect(killedOnce == Array(SyncBatchOracle.boundaries[stretch.positions]))
        #expect(Set(beforeFinal).isSubset(of: Set(killedTwice)))
        #expect(Set(killedTwice).isSubset(of: Set(killedOnce)))
    }
}

/// A stretch of the operation's boundaries between two commits, one test case each: a kill anywhere in it leaves the
/// same store, so the matrix images it once (the last stretch again after each add the center records) and each case
/// stays within its time target. Together the stretches cover
/// every boundary of `SyncBatchOracle.boundaries`.
struct SyncBatchStretch: Sendable, CustomTestStringConvertible {
    /// The positions of the stretch's boundaries in the operation's list.
    let positions: Range<Int>

    /// The stretches: each runs from just after a commit (from the start for the first) up to and including the next
    /// commit's `store.beforeCommit`; the pass's final commit joins the stretch before it.
    static var all: [SyncBatchStretch] {
        let boundaries = SyncBatchOracle.boundaries
        let starts = [0] + boundaries.indices.filter { boundaries[$0].hasPrefix("store.afterCommit#") }.dropLast()
        return starts.indices.map { index in
            SyncBatchStretch(positions: starts[index]..<(index + 1 < starts.count ? starts[index + 1] : boundaries.count))
        }
    }

    /// The name in test results: the stretch's first and last boundary.
    var testDescription: String {
        "\(SyncBatchOracle.boundaries[positions.lowerBound]) to \(SyncBatchOracle.boundaries[positions.upperBound - 1])"
    }
}

/// BB-A4's operation and recovery over `PipelineOwner`. The seed holds the account's Olm account with its keys
/// published, and the rooms' first response applied and passed; the operation is one owner applying the batch and
/// running one reconciler pass; the recovery is the next owner applying whatever is left and passing until quiet.
struct SyncBatchScenario: CrashScenario {
    /// The script the seed makes and every incarnation serves.
    let script = SyncBatchScriptSlot()

    /// Everything an owner leaves for the next lies under the root: the store and the center's journal; each
    /// incarnation builds its own server, clocks and keys, and the script it serves is fixed by the seed.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Every named point of the sync pipeline and the pass the operation must reach in its scope.
    var namedPoints: [String] {
        [
            "sync.afterParse", "e2ee.afterToDevice", "sync.beforeCommit", "sync.afterStatePart", "sync.afterSegment", "sync.afterCommitBeforePublish",
            "notify.afterDecisionBeforeAdd", "notify.afterAddBeforeRecord", "center.afterAdd", "notify.afterRemoveBeforePassEnd",
        ]
    }

    /// The store, the account's keys and the script, then the first two responses and the passes after them.
    func seed(_ root: URL) async throws {
        try await PipelineOwner.createStore(at: root)
        script.keep(try await SyncBatchScript.make(root: root))
        let owner = try await open(root, answering: [.initial, .b0])
        try await owner.sync(untilSince: SyncBatchScript.Token.b1.since)
        try await owner.passesUntilQuiet()
        await owner.release()
    }

    /// The batch, then one regular pass.
    func operate(_ process: CrashProcess) async throws {
        let owner = try await open(process.incarnation.root, answering: [.b1])
        process.onEnd { await owner.release() }
        try await owner.sync(untilSince: SyncBatchScript.Token.b2.since)
        guard process.incarnation.isAlive else {
            throw PipelineFailure.cancelled
        }
        _ = try await owner.reconciler.pass()
    }

    /// The next owner: the position the kill left, then the engine from it to the end of the script and passes until
    /// quiet.
    func recover(_ process: CrashProcess) async throws -> SyncBatchObservation {
        let owner = try await open(process.incarnation.root, answering: Set(SyncBatchScript.Token.allCases))
        process.onEnd { await owner.release() }
        let left = try await owner.readers.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot)?.rawValue }.value
        try await owner.sync(untilSince: SyncBatchScript.Token.b2.since)
        try await owner.passesUntilQuiet()
        return try await SyncBatchObservation.read(owner, script: try script.seeded(), left: left)
    }

    /// An owner of the root serving the script's responses from `answering`.
    private func open(_ root: URL, answering: Set<SyncBatchScript.Token>) async throws -> PipelineOwner {
        let script = try script.seeded()
        return try await PipelineOwner.open(root, route: script.route(answering: answering), device: script.device, budget: try SyncBatchScript.budget)
    }
}

/// What a successor left: the position before and after it ran, and what the store and the center hold of the batch.
struct SyncBatchObservation: Sendable {
    /// The stored token the killed owner left, before the successor ran.
    let left: String?
    /// The stored token after the successor.
    let position: String?
    /// The decrypted body of each of bob's encrypted events, in order.
    let bodies: [String?]
    /// Decrypted payload rows.
    let decryptions: Int64
    /// Undecryptable rows.
    let undecryptable: Int64
    /// How often each event of the batch is placed in its room's main sequence.
    let placements: [String: Int64]
    /// The encrypted room's current topic event.
    let topic: String?
    /// The members room's member and state coverage codes, `member|state`.
    let membersCoverage: String?
    /// The members room's joined members.
    let membersJoined: Int64
    /// The joined room's main sequence, oldest first.
    let joinedTimeline: [String]
    /// The joined room's joined members.
    let joinedMembers: Int64
    /// The joined room's own membership code.
    let joinedOwnMembership: Int64?
    /// The center's state.
    let center: CenterState

    /// Reads the observation through `owner`, after the successor found `left`.
    static func read(_ owner: PipelineOwner, script: SyncBatchScript, left: String?) async throws -> SyncBatchObservation {
        let encryptedRoom = try RoomId(script.encryptedRoom)
        let membersRoom = try RoomId(SyncBatchScript.membersRoom)
        let joinedRoom = try RoomId(SyncBatchScript.joinedRoom)
        let encrypted = try script.encryptedEventIds.map { try EventId($0) }
        let placed = script.encryptedEventIds + SyncBatchScript.newMemberJoins + SyncBatchScript.joinedHistory
            + [SyncBatchScript.joinedOwnJoin]
        let center = try owner.center.state()
        return try await owner.readers.read { snapshot throws(StoreFailure) in
            var placements: [String: Int64] = [:]
            for event in placed {
                placements[event] = try snapshot.query(BatchPlacements.ofEvent, event).first ?? 0
            }
            return SyncBatchObservation(
                left: left, position: try EngineProbes.token(snapshot)?.rawValue,
                bodies: try encrypted.map { event throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) },
                decryptions: try snapshot.query(BatchCount.decrypted, NoBindings()).first ?? 0,
                undecryptable: try snapshot.query(BatchCount.undecryptable, NoBindings()).first ?? 0, placements: placements,
                topic: try snapshot.query(BatchProbe.topic, encryptedRoom.rawValue).first,
                membersCoverage: try EngineProbes.coverage(of: membersRoom, snapshot), membersJoined: try EngineProbes.joinedMembers(of: membersRoom, snapshot),
                joinedTimeline: try snapshot.query(BatchProbe.mainSequence, joinedRoom.rawValue),
                joinedMembers: try EngineProbes.joinedMembers(of: joinedRoom, snapshot),
                joinedOwnMembership: try EngineProbes.ownMembership(of: joinedRoom, snapshot), center: center)
        }.value
    }
}

/// BB-A4's oracle over a successor's observation.
enum SyncBatchOracle {
    /// Every boundary the operation reaches, in order: the ownership bump; the batch's seven units under
    /// `SyncBatchScript.budget` (the first head portion with two to-device events; the second with the third and the
    /// encrypted room; the members room's state part and final part; the joined room's two state parts and final
    /// part), each inside and around its commit; the publication; the pass's removal of nothing, its decision, its three
    /// adds each recorded, and its commit.
    static let boundaries = [
        "lease.afterBump#1", "sync.afterParse#1", "e2ee.afterToDevice(0)#1", "e2ee.afterToDevice(1)#2",
        "sync.beforeCommit#1", "store.beforeCommit#1", "store.afterCommit#1", "sync.afterSegment(0)#1",
        "e2ee.afterToDevice(0)#3", "sync.beforeCommit#2", "store.beforeCommit#2", "store.afterCommit#2", "sync.afterSegment(1)#2",
        "sync.beforeCommit#3", "store.beforeCommit#3", "store.afterCommit#3", "sync.afterStatePart(2)#1",
        "sync.beforeCommit#4", "store.beforeCommit#4", "store.afterCommit#4", "sync.afterSegment(3)#3",
        "sync.beforeCommit#5", "store.beforeCommit#5", "store.afterCommit#5", "sync.afterStatePart(4)#2",
        "sync.beforeCommit#6", "store.beforeCommit#6", "store.afterCommit#6", "sync.afterStatePart(5)#3",
        "sync.beforeCommit#7", "store.beforeCommit#7", "store.afterCommit#7", "sync.afterSegment(6)#4",
        "sync.afterCommitBeforePublish#1", "notify.afterRemoveBeforePassEnd#1", "notify.afterDecisionBeforeAdd#1",
        "center.afterAdd#1", "notify.afterAddBeforeRecord(0)#1", "center.afterAdd#2", "notify.afterAddBeforeRecord(1)#2",
        "center.afterAdd#3", "notify.afterAddBeforeRecord(2)#3", "store.beforeCommit#8", "store.afterCommit#8",
    ]
    /// The commit of the batch's final unit, the one that moves the position: a kill at any boundary from it on
    /// leaves the batch's `next_batch`, at any boundary before it the batch's `since`.
    static let finalUnitCommit = "store.afterCommit#7"

    /// Every way `observation` breaks BB-A4 after `step`.
    static func violations(of observation: SyncBatchObservation, after step: CrashMatrixCase) -> [String] {
        var found: [String] = []
        if let expected = expectedLeft(after: step), observation.left != expected {
            found.append("the kill left the position \(observation.left ?? "none"), expected \(expected)")
        }
        if observation.left != "b1", observation.left != "b2" {
            found.append("the kill left the position \(observation.left ?? "none")")
        }
        if observation.position != "b2" {
            found.append("position \(observation.position ?? "none") after recovery")
        }
        if observation.bodies != SyncBatchScript.encryptedBodies {
            found.append("decrypted bodies \(observation.bodies)")
        }
        if observation.decryptions != 3 || observation.undecryptable != 0 {
            found.append("\(observation.decryptions) decryptions, \(observation.undecryptable) undecryptable")
        }
        let misplaced = observation.placements.filter { $0.value != 1 }.sorted { $0.key < $1.key }
        if !misplaced.isEmpty {
            found.append("placements \(misplaced.map { "\($0.key)×\($0.value)" })")
        }
        if observation.topic != SyncBatchScript.topicEvent {
            found.append("encrypted room: topic \(observation.topic ?? "none")")
        }
        if observation.membersJoined != 5 || observation.membersCoverage != "2|2" {
            found.append("members room: \(observation.membersJoined) joined, coverage \(observation.membersCoverage ?? "none")")
        }
        if observation.joinedTimeline != SyncBatchScript.joinedHistory + [SyncBatchScript.joinedOwnJoin] || observation.joinedMembers != 3
            || observation.joinedOwnMembership != 1
        {
            found.append(
                "joined room: \(observation.joinedTimeline.count) timeline events, \(observation.joinedMembers) joined, own membership \(observation.joinedOwnMembership.map(String.init) ?? "none")"
            )
        }
        found += presentations(observation.center)
        return found
    }

    /// The presentation violations: a message without exactly one notification added once, or any add beyond those.
    private static func presentations(_ center: CenterState) -> [String] {
        var found: [String] = []
        for body in SyncBatchScript.encryptedBodies {
            let identifiers = Set(center.adds.filter { $0.request.content.body.contains(body) }.map(\.request.identifier))
            if identifiers.count != 1 || identifiers.contains(where: { center.adds(of: $0).count != 1 }) {
                found.append("\(body): \(identifiers.count) notifications, \(identifiers.map { center.adds(of: $0).count }) adds")
            }
        }
        if center.adds.count != SyncBatchScript.encryptedBodies.count {
            found.append("\(center.adds.count) adds in all")
        }
        return found
    }

    /// The position a kill at `step`'s boundary leaves: the batch's `since` before its final unit committed, its
    /// `next_batch` after; none for a double kill, whose second owner may have started from either.
    private static func expectedLeft(after step: CrashMatrixCase) -> String? {
        switch step {
        case .uninterrupted:
            return "b2"
        case .killedTwice:
            return nil
        case .killed(let boundary):
            guard let position = boundaries.firstIndex(of: boundary.text), let final = boundaries.firstIndex(of: finalUnitCommit) else {
                return nil
            }
            return position < final ? "b1" : "b2"
        }
    }
}

/// How often an event is placed in a main sequence.
private enum BatchPlacements: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT COUNT(*) FROM timeline_item AS ti
        JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
        JOIN event_ref AS er ON er.event_nid = ti.event_nid
        WHERE er.event_id = ?1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads of the batch's rooms.
private enum BatchProbe: StoreQuery {
    /// A room's current topic event, by room ID.
    case topic
    /// A room's main-sequence events, oldest first, by room ID.
    case mainSequence

    /// The room ID.
    typealias Bindings = String
    /// An event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .topic:
            """
            SELECT er.event_id FROM room_state AS s
            JOIN room_ref AS r ON r.room_nid = s.room_nid
            JOIN event_ref AS er ON er.event_nid = s.event_nid
            WHERE r.room_id = ?1 AND s.type = 'm.room.topic' AND s.state_key = ''
            """
        case .mainSequence:
            """
            SELECT er.event_id FROM timeline_item AS ti
            JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
            JOIN room_ref AS r ON r.room_nid = ts.room_nid
            JOIN event_ref AS er ON er.event_nid = ti.event_nid
            WHERE r.room_id = ?1 AND ti.kind = 1
            ORDER BY ti.order_key
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Row counts of EI's decryption tables.
private enum BatchCount: StoreQuery {
    /// `decrypted_event` rows.
    case decrypted
    /// `undecryptable` rows.
    case undecryptable

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .decrypted: "SELECT COUNT(*) FROM decrypted_event"
        case .undecryptable: "SELECT COUNT(*) FROM undecryptable"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
