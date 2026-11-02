import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// C10 in process (docs/research/FAILURE-MODES.md C10, C40; EI 1.2 E2, 1.13, 1.15, 1.16; backbone 2.2, 2.4;
/// docs/TESTING.md rule 5): the account's crypto effects and its sync position, killed at every boundary they reach,
/// once and again in recovery, never disagree with what the server and bob hold. One owner applies a batch carrying
/// three of bob's room keys over Olm in one to-device unit (C40) and a one-time-key count that asks for an upload, runs
/// the upload, then imports two messages the UI queued for a room that rotates its Megolm session after every message
/// and runs their key shares and sends (`CryptoEffectsScript`). The server's side outlives each kill under the root
/// (`EffectsServer`), and bob is forked from the seed for every case and decrypts what the server holds for him.
@Suite(.scratchDirectory)
struct CryptoEffectsCrashMatrixTests {
    /// For each stretch of the operation between two commits, the matrix kills the owner at every boundary of the
    /// stretch, and again at the successor's first boundary of the same name; the dry runs list every boundary of the
    /// operation, the same in every case: each of EI's effects points (the to-device events of the batch, the key batch
    /// and its upload, the Olm successor, the share before and after its `PUT`, the send before and after its `PUT`),
    /// each effect request's delivery and application at the server, each commit and the batch's sync points. Every
    /// successor converges: the position is the batch's `next_batch`; bob's three messages are decrypted, placed and
    /// presented once and their three sessions stored from index 0; the server holds one event per account message and
    /// the 40 one-time keys of one generated batch, with no upload refused; bob decrypts each of the account's messages
    /// exactly once from exactly one room key each, with no Olm or Megolm failure and no replay; every key share is
    /// sent or withheld and no intent is left unfinished. A kill before the batch's commit leaves the stored position at
    /// the batch's `since`, a kill after it at its `next_batch`.
    @Test(arguments: CryptoEffectsStretch.all)
    func cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary(of stretch: CryptoEffectsStretch) async throws {
        // Arrange
        let scenario = CryptoEffectsScenario()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario, killing: .positions(stretch.positions)) { step, observation in
            CryptoEffectsOracle.violations(of: observation, after: step)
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
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.map(\.text) == CryptoEffectsOracle.boundaries)
        #expect(killedOnce == Array(CryptoEffectsOracle.boundaries[stretch.positions]))
        #expect(Set(killedTwice).isSubset(of: Set(killedOnce)))
        #expect(stretch.positions.isEmpty || !killedTwice.isEmpty)
    }
}

/// A stretch of the operation's boundaries between two commits, one test case each: a kill anywhere in it leaves the
/// same store, so the matrix images it once and each case stays within its time target. Together the stretches cover
/// every boundary of `CryptoEffectsOracle.boundaries`.
struct CryptoEffectsStretch: Sendable, CustomTestStringConvertible {
    /// The positions of the stretch's boundaries in the operation's list.
    let positions: Range<Int>

    /// The stretches: each runs from just after a commit (from the start for the first) up to and including the next
    /// commit's `store.beforeCommit`; the last commit joins the stretch before it.
    static var all: [CryptoEffectsStretch] {
        let boundaries = CryptoEffectsOracle.boundaries
        let starts = [0] + boundaries.indices.filter { boundaries[$0].hasPrefix("store.afterCommit#") }.dropLast()
        return starts.indices.map { index in
            CryptoEffectsStretch(positions: starts[index]..<(index + 1 < starts.count ? starts[index + 1] : boundaries.count))
        }
    }

    /// The name in test results: the stretch's first and last boundary.
    var testDescription: String {
        guard !positions.isEmpty else {
            return "no boundary"
        }
        return "\(CryptoEffectsOracle.boundaries[positions.lowerBound]) to \(CryptoEffectsOracle.boundaries[positions.upperBound - 1])"
    }
}

/// C10's operation and recovery over `EffectsOwner`. The seed holds the account's Olm account with its keys published,
/// both rooms joined from the first response, bob's and the account's devices queried, and the account's two messages
/// in the inbox; the operation is one owner applying the batch, running its intents (the key upload), importing the
/// messages and running their intents (shares, to-device requests, sends); the recovery is the next owner doing whatever
/// is left the same way and passing until quiet.
struct CryptoEffectsScenario: CrashScenario {
    /// The script the seed makes and every incarnation serves.
    let script = CryptoEffectsScriptSlot()

    /// Everything an owner leaves for the next lies under the root: the store, the inbox, the center's journal and the
    /// server's ledger; each incarnation builds its own server over that ledger, its own clocks and keys.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Every named point the operation must reach in its scope: EI's effects points, the sync points of the batch,
    /// and the server boundaries of the effect requests.
    var namedPoints: [String] {
        [
            "sync.afterParse", "e2ee.afterToDevice", "sync.beforeCommit", "sync.afterSegment", "sync.afterCommitBeforePublish",
            "e2ee.afterKeyBatchGenerated", "e2ee.afterKeyUploadPutBeforeRecord", "e2ee.afterOlmSuccessorBeforeCommit",
            "e2ee.afterShareCommitBeforePut", "e2ee.afterToDevicePutBeforeRecord", "send.afterFreezeBeforePut", "send.afterPutBeforeRecord",
            "net.beforeDeliver", "net.afterApply",
        ]
    }

    /// The store, the account's keys and the script, the identity gate confirmed, then the first two responses, the
    /// device queries the joins start, and the account's two messages submitted to the inbox.
    func seed(_ root: URL) async throws {
        try await PipelineOwner.createStore(at: root)
        let made = try await CryptoEffectsScript.make(root: root)
        script.keep(made)
        let owner = try await EffectsOwner.open(root, script: made, answering: [.initial, .c0])
        do {
            try await owner.confirmIdentityGate()
            try await owner.pipeline.sync(untilSince: CryptoEffectsScript.Token.c1.since)
            try await owner.settle()
            try await owner.submitOutboundMessages(made)
            try await owner.pipeline.passesUntilQuiet()
        } catch {
            await owner.release()
            throw error
        }
        await owner.release()
    }

    /// The batch and its intents, then the inbox's messages and theirs.
    func operate(_ process: CrashProcess) async throws {
        let owner = try await EffectsOwner.open(process.incarnation.root, script: try script.seeded(), answering: [.c1])
        process.onEnd { await owner.release() }
        try await owner.pipeline.sync(untilSince: CryptoEffectsScript.Token.c2.since)
        try Self.alive(process)
        try await owner.settle()
        try Self.alive(process)
        try await owner.importCommands()
        try Self.alive(process)
        try await owner.settle()
    }

    /// The next owner: the position the kill left, then the same steps from there and passes until quiet.
    func recover(_ process: CrashProcess) async throws -> CryptoEffectsObservation {
        let script = try script.seeded()
        let owner = try await EffectsOwner.open(process.incarnation.root, script: script, answering: Set(CryptoEffectsScript.Token.allCases))
        process.onEnd { await owner.release() }
        let left = try await owner.pipeline.readers.read { snapshot throws(StoreFailure) in try EngineProbes.token(snapshot)?.rawValue }.value
        try await owner.pipeline.sync(untilSince: CryptoEffectsScript.Token.c2.since)
        try await owner.settle()
        try await owner.importCommands()
        try await owner.settle()
        try await owner.pipeline.passesUntilQuiet()
        return try await CryptoEffectsObservation.read(owner, script: script, left: left)
    }

    /// Throws when the incarnation was killed, so a doomed operation stops at its next step.
    private static func alive(_ process: CrashProcess) throws {
        guard process.incarnation.isAlive else {
            throw PipelineFailure.cancelled
        }
    }
}

/// What a successor left: the position before and after it ran, what the store and the center hold of bob's batch and
/// of the account's effects, what the server holds, and what bob made of it.
struct CryptoEffectsObservation: Sendable {
    /// The stored token the killed owner left, before the successor ran.
    let left: String?
    /// The stored token after the successor.
    let position: String?
    /// The decrypted body of each of bob's encrypted events, in order.
    let inboundBodies: [String?]
    /// Decrypted payload rows.
    let decryptions: Int64
    /// Undecryptable rows.
    let undecryptable: Int64
    /// How often each of bob's events is placed in its room's main sequence.
    let placements: [String: Int64]
    /// The first known index of each of bob's three sessions as stored; absent when the session is missing.
    let inboundSessions: [Int64?]
    /// The state code of every key share, by session and device.
    let shareStates: [Int64]
    /// `kind:state:step:last failure` of every intent that has not succeeded.
    let unfinishedIntents: [String]
    /// What the server holds.
    let ledger: EffectsLedger
    /// Bob's counts after his one sync of what the server holds for him.
    let bob: PeerCounts
    /// The bodies of the account's events bob saw in the outbound room, in order (absent for one he could not decrypt).
    let bobBodies: [String?]
    /// The center's state.
    let center: CenterState

    /// Reads the observation through `owner`, after the successor found `left`, and forks bob from the seed to sync
    /// what the server holds for him.
    static func read(_ owner: EffectsOwner, script: CryptoEffectsScript, left: String?) async throws -> CryptoEffectsObservation {
        let inbound = try script.inboundEventIds.map { try EventId($0) }
        let sessions = script.inboundEvents.map { event in
            (try? JSONDocument.parse(Array(event.content.utf8)).root.value().field("session_id")?.textValue) ?? nil
        }
        let ledger = owner.server.current
        let bob = await script.bob.fork(over: BobsInbox.server(for: ledger, bob: script.bobDevice, room: script.outboundRoom))
        _ = try await bob.sync()
        let bobBodies = await bob.messages(in: try RoomId(script.outboundRoom)).filter { $0.eventId.hasPrefix("$effects_sent_") }.map(\.body)
        let counts = await bob.counts
        let center = try owner.pipeline.center.state()
        let ids = script.inboundEventIds
        return try await owner.pipeline.readers.read { snapshot throws(StoreFailure) in
            var placements: [String: Int64] = [:]
            for event in ids {
                placements[event] = try snapshot.query(EffectsCount.placementsOfEvent, event).first ?? 0
            }
            return CryptoEffectsObservation(
                left: left, position: try EngineProbes.token(snapshot)?.rawValue,
                inboundBodies: try inbound.map { event throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) },
                decryptions: try snapshot.query(EffectsTotal.decrypted, NoBindings()).first ?? 0,
                undecryptable: try snapshot.query(EffectsTotal.undecryptable, NoBindings()).first ?? 0, placements: placements,
                inboundSessions: try sessions.map { session throws(StoreFailure) -> Int64? in
                    guard let session else {
                        return nil
                    }
                    return try snapshot.query(EffectsCount.firstIndexOfSession, session).first
                },
                shareStates: try snapshot.query(EffectsCodes.shareStates, NoBindings()),
                unfinishedIntents: try snapshot.query(EffectsTexts.unfinishedIntents, NoBindings()), ledger: ledger, bob: counts,
                bobBodies: bobBodies, center: center)
        }.value
    }
}

/// C10's oracle over a successor's observation.
enum CryptoEffectsOracle {
    /// Every boundary the operation reaches, in order: the ownership bump and the inbox's opening; the batch's one unit
    /// (its three to-device events, the commit with the position, the publication); the key upload (the batch it
    /// generates, its request at the server, its record); the import of the two messages; then for each message its
    /// preparation, the Olm-encrypted share of its new session (the successor committed with the frozen body, the
    /// request at the server, its record), the Megolm encryption and the frozen send, the send at the server and its
    /// record.
    static let boundaries = [
        "lease.afterBump#1", "shared.inbox.beforeCommit#1", "shared.inbox.afterCommit#1",
        "sync.afterParse#1", "e2ee.afterToDevice(0)#1", "e2ee.afterToDevice(1)#2", "e2ee.afterToDevice(2)#3", "sync.beforeCommit#1",
        "store.beforeCommit#1", "store.afterCommit#1", "sync.afterSegment(0)#1", "sync.afterCommitBeforePublish#1",
        "store.beforeCommit#2", "store.afterCommit#2", "e2ee.afterKeyBatchGenerated#1", "net.beforeDeliver#1", "net.afterApply#1",
        "e2ee.afterKeyUploadPutBeforeRecord#1", "store.beforeCommit#3", "store.afterCommit#3",
        "store.beforeCommit#4", "store.afterCommit#4", "shared.inbox.beforeCommit#2", "shared.inbox.afterCommit#2",
        "store.beforeCommit#5", "store.afterCommit#5", "store.beforeCommit#6", "store.afterCommit#6", "store.beforeCommit#7", "store.afterCommit#7",
        "e2ee.afterOlmSuccessorBeforeCommit#1", "store.beforeCommit#8", "store.afterCommit#8", "e2ee.afterShareCommitBeforePut#1",
        "net.beforeDeliver#2", "net.afterApply#2", "e2ee.afterToDevicePutBeforeRecord#1", "store.beforeCommit#9", "store.afterCommit#9",
        "store.beforeCommit#10", "store.afterCommit#10", "send.afterFreezeBeforePut#1", "net.beforeDeliver#3", "net.afterApply#3",
        "send.afterPutBeforeRecord#1", "store.beforeCommit#11", "store.afterCommit#11",
        "store.beforeCommit#12", "store.afterCommit#12", "store.beforeCommit#13", "store.afterCommit#13", "store.beforeCommit#14", "store.afterCommit#14",
        "e2ee.afterOlmSuccessorBeforeCommit#2", "store.beforeCommit#15", "store.afterCommit#15", "e2ee.afterShareCommitBeforePut#2",
        "net.beforeDeliver#4", "net.afterApply#4", "e2ee.afterToDevicePutBeforeRecord#2", "store.beforeCommit#16", "store.afterCommit#16",
        "store.beforeCommit#17", "store.afterCommit#17", "send.afterFreezeBeforePut#2", "net.beforeDeliver#5", "net.afterApply#5",
        "send.afterPutBeforeRecord#2", "store.beforeCommit#18", "store.afterCommit#18",
    ]
    /// The commit of the batch's one unit, the one that moves the position: a kill at any boundary from it on leaves the
    /// batch's `next_batch`, at any boundary before it the batch's `since`.
    static let batchCommit = "store.afterCommit#1"
    /// The one-time keys one generated batch uploads: from the reported count up to the target.
    static let uploadedKeys = CryptoEffectsScript.targetOneTimeKeys - CryptoEffectsScript.reportedOneTimeKeys

    /// Every way `observation` breaks C10 after `step`.
    static func violations(of observation: CryptoEffectsObservation, after step: CrashMatrixCase) -> [String] {
        var found: [String] = []
        if let expected = expectedLeft(after: step), observation.left != expected {
            found.append("the kill left the position \(observation.left ?? "none"), expected \(expected)")
        }
        if observation.left != "c1", observation.left != "c2" {
            found.append("the kill left the position \(observation.left ?? "none")")
        }
        if observation.position != "c2" {
            found.append("position \(observation.position ?? "none") after recovery")
        }
        found += inbound(observation)
        found += outbound(observation)
        return found
    }

    /// Bob's batch: each message decrypted, placed and presented once, each of its sessions stored from index 0.
    private static func inbound(_ observation: CryptoEffectsObservation) -> [String] {
        var found: [String] = []
        if observation.inboundBodies != CryptoEffectsScript.inboundBodies {
            found.append("decrypted bodies \(observation.inboundBodies)")
        }
        if observation.decryptions != 3 || observation.undecryptable != 0 {
            found.append("\(observation.decryptions) decryptions, \(observation.undecryptable) undecryptable")
        }
        let misplaced = observation.placements.filter { $0.value != 1 }.sorted { $0.key < $1.key }
        if !misplaced.isEmpty {
            found.append("placements \(misplaced.map { "\($0.key)×\($0.value)" })")
        }
        if observation.inboundSessions != [0, 0, 0] {
            found.append("bob's sessions stored from \(observation.inboundSessions)")
        }
        for body in CryptoEffectsScript.inboundBodies {
            let identifiers = Set(observation.center.adds.filter { $0.request.content.body.contains(body) }.map(\.request.identifier))
            if identifiers.count != 1 || identifiers.contains(where: { observation.center.adds(of: $0).count != 1 }) {
                found.append("\(body): \(identifiers.count) notifications, \(identifiers.map { observation.center.adds(of: $0).count }) adds")
            }
        }
        if observation.center.adds.count != CryptoEffectsScript.inboundBodies.count {
            found.append("\(observation.center.adds.count) adds in all")
        }
        return found
    }

    /// The account's effects: one server event per message, one generated key batch at the server, bob decrypting each
    /// message once from one room key each, every share settled and every intent finished.
    private static func outbound(_ observation: CryptoEffectsObservation) -> [String] {
        var found: [String] = []
        let ledger = observation.ledger
        if ledger.events.count != CryptoEffectsScript.outboundBodies.count || Set(ledger.events.map(\.transaction)).count != ledger.events.count
            || ledger.events.contains(where: { $0.type != "m.room.encrypted" })
        {
            found.append("the server holds \(ledger.events.map { "\($0.type) \($0.transaction)" }) of the account")
        }
        if ledger.oneTimeKeys.count != uploadedKeys || ledger.refusedUploads != 0 {
            found.append("the server holds \(ledger.oneTimeKeys.count) uploaded one-time keys, \(ledger.refusedUploads) uploads refused")
        }
        if observation.bobBodies != CryptoEffectsScript.outboundBodies {
            found.append("bob decrypted \(observation.bobBodies)")
        }
        let bob = observation.bob
        let messages = CryptoEffectsScript.outboundBodies.count
        if bob.decrypted != messages || bob.roomKeysReceived != messages || bob.toDeviceDecrypted != messages || bob.toDeviceFailures != 0
            || bob.decryptionFailures != 0 || bob.replays != 0 || bob.waiting != 0
        {
            found.append(
                "bob: \(bob.decrypted) decrypted, \(bob.roomKeysReceived) room keys, \(bob.toDeviceDecrypted) to-device decrypted, \(bob.toDeviceFailures) Olm failures, \(bob.decryptionFailures) Megolm failures, \(bob.replays) replays, \(bob.waiting) waiting"
            )
        }
        let settled: Set<Int64> = [ShareState.sent.rawValue, ShareState.withheld.rawValue]
        if observation.shareStates.isEmpty || observation.shareStates.contains(where: { !settled.contains($0) }) {
            found.append("key shares in states \(observation.shareStates)")
        }
        if !observation.unfinishedIntents.isEmpty {
            found.append("unfinished intents \(observation.unfinishedIntents)")
        }
        return found
    }

    /// The position a kill at `step`'s boundary leaves: the batch's `since` before its commit, its `next_batch` after;
    /// none for a double kill, whose second owner may have started from either.
    private static func expectedLeft(after step: CrashMatrixCase) -> String? {
        switch step {
        case .uninterrupted:
            return "c2"
        case .killedTwice:
            return nil
        case .killed(let boundary):
            guard let position = boundaries.firstIndex(of: boundary.text), let commit = boundaries.firstIndex(of: batchCommit) else {
                return nil
            }
            return position < commit ? "c1" : "c2"
        }
    }
}

/// Counts by one text binding.
private enum EffectsCount: StoreQuery {
    /// How often an event is placed in a main sequence, by event ID.
    case placementsOfEvent
    /// The first known index of an inbound Megolm session, by session ID.
    case firstIndexOfSession

    /// The event or session ID.
    typealias Bindings = String
    /// The count or index.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .placementsOfEvent:
            """
            SELECT COUNT(*) FROM timeline_item AS ti
            JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
            JOIN event_ref AS er ON er.event_nid = ti.event_nid
            WHERE er.event_id = ?1
            """
        case .firstIndexOfSession:
            "SELECT first_index FROM inbound_megolm WHERE session_id = ?1"
        }
    }

    /// `sync` for placements, `e2ee` for sessions.
    var module: SchemaModuleID {
        switch self {
        case .placementsOfEvent: .sync
        case .firstIndexOfSession: .e2ee
        }
    }
}

/// Row counts of EI's decryption tables.
private enum EffectsTotal: StoreQuery {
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

/// The state codes of every key share.
private enum EffectsCodes: StoreQuery {
    /// By session and device.
    case shareStates

    /// No parameters.
    typealias Bindings = NoBindings
    /// A `ShareState` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM key_share ORDER BY session_id, device_id" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Intents that have not succeeded.
private enum EffectsTexts: StoreQuery {
    /// Every intent whose state is not `succeeded`, oldest first, as `kind:state:step:last failure`.
    case unfinishedIntents

    /// No parameters.
    typealias Bindings = NoBindings
    /// `kind:state:step:last failure`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT kind || ':' || state || ':' || step || ':' || COALESCE(last_failure, '') FROM intent WHERE state != 4 ORDER BY created_commit, rowid"
    }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
