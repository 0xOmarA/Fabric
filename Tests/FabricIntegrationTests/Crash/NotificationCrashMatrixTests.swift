import FabricCore
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import Foundation
import Testing

/// PN-S4 in process (docs/architecture/10-process-and-notifications.md PN 4.3, PN-S4; docs/TESTING.md rule 5): the
/// notification pipeline killed at every boundary it reaches, once and again in recovery, and every successor presents
/// each message exactly once.
@Suite(.scratchDirectory)
struct NotificationCrashMatrixTests {
    /// An owner applies response A (ten messages in four rooms and the account's receipt at an earlier, delivered
    /// message) segment by segment, runs a regular pass, applies response B (ten more) and yields with its last pass,
    /// called directly. Killed at every sync point, every store commit, every `notify.*` point of the passes
    /// (`afterDecisionBeforeAdd`, `afterRemoveBeforePassEnd`, `afterAddBeforeRecord(k)`, `midLastPass`) and after
    /// every add the center recorded (`center.afterAdd`), and again at the successor's first boundary of the same name,
    /// the last successor leaves each of the twenty messages with one candidate and one add, delivered, and the
    /// earlier notification removed and never added again.
    @Test func notificationMatrixPresentsEachMessageOnceAtEveryBoundary() async throws {
        // Arrange
        let scenario = PipelineScenario()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observation in observation.violations }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(Self.reaches(of: "notify.afterAddBeforeRecord", in: report) == 20)
        #expect(Self.reaches(of: "center.afterAdd", in: report) == 20)
        #expect(Self.reaches(of: "notify.afterDecisionBeforeAdd", in: report) == 2)
        #expect(Self.reaches(of: "notify.afterRemoveBeforePassEnd", in: report) == 2)
        #expect(Self.reaches(of: "notify.midLastPass", in: report) == 1)
        #expect(Self.reaches(of: "sync.afterCommitBeforePublish", in: report) == 2)
        #expect(Self.reaches(of: "sync.afterSegment", in: report) >= 4)
        #expect(report.cases.count > report.boundaries.count)
    }

    /// How often the operation reached points named `name`.
    private static func reaches(of name: String, in report: CrashMatrixReport) -> Int {
        report.boundaries.filter { $0.point.name == name }.count
    }
}

/// PN-S4's operation and recovery over `PipelineOwner`; the seed holds the four rooms and the earlier message,
/// delivered.
struct PipelineScenario: CrashScenario {
    /// The points the operation must reach in its scope.
    var namedPoints: [String] {
        [
            "sync.afterParse", "sync.beforeCommit", "sync.afterSegment", "sync.afterCommitBeforePublish", "notify.afterDecisionBeforeAdd",
            "notify.afterRemoveBeforePassEnd", "notify.afterAddBeforeRecord", "notify.midLastPass", "center.afterAdd",
        ]
    }

    /// The store, the rooms' initial sync, `early` and the pass that delivers it.
    func seed(_ root: URL) async throws {
        try await PipelineOwner.createStore(at: root)
        let owner = try await PipelineOwner.open(root, answering: [.initial, .s0])
        try await owner.sync(until: .s1)
        try await owner.passesUntilQuiet()
        await owner.release()
    }

    /// Response A, a regular pass, response B (answered only after the pass, so every run reaches the same points in
    /// the same order) and the yielding owner's last pass.
    func operate(_ process: CrashProcess) async throws {
        let owner = try await PipelineOwner.open(process.incarnation.root, answering: [.s1])
        process.onEnd { await owner.release() }
        let engine = owner.startEngine()
        try await engine.arrival(from: .s2)
        try alive(process)
        try await owner.reconciler.pass()
        try alive(process)
        if let response = SyncScript.response(after: .s2) {
            owner.server.answer(.sync, with: response)
        }
        try await engine.arrival(from: .s3)
        try await engine.stop()
        try alive(process)
        await owner.reconciler.finalPass()
    }

    /// The next owner: the engine from the stored position to the end of the script, then passes until quiet.
    func recover(_ process: CrashProcess) async throws -> PipelineObservation {
        let owner = try await PipelineOwner.open(process.incarnation.root, answering: [.initial, .s0, .s1, .s2])
        process.onEnd { await owner.release() }
        try await owner.sync(until: .s3)
        try await owner.passesUntilQuiet()
        return try await PipelineObservation.read(owner)
    }

    /// Stops a killed incarnation's body.
    private func alive(_ process: CrashProcess) throws {
        guard process.incarnation.isAlive else {
            throw PipelineFailure.cancelled
        }
    }
}

/// What a successor left: the center's journal and the ledger's candidates of the script's messages.
struct PipelineObservation: Sendable {
    /// The center's state.
    let center: CenterState
    /// The candidates' states of each presented message's event, by body.
    let candidates: [String: [CandidateState]]

    /// Reads the observation through `owner`.
    static func read(_ owner: PipelineOwner) async throws -> PipelineObservation {
        let center = try owner.center.state()
        let rooms = try SyncScript.rooms.map { try RoomId($0) }
        let candidates = try await owner.readers.read { snapshot throws(StoreFailure) -> [String: [CandidateState]] in
            var all: [LedgerCandidate] = []
            for room in rooms {
                all += try LedgerInspection.candidates(of: room, in: snapshot)
            }
            var states: [String: [CandidateState]] = [:]
            for body in SyncScript.presented {
                let nid = try snapshot.query(EventNidQuery.byId, SyncScript.eventId(of: body)).first
                states[body] = all.filter { $0.event?.value == nid }.map(\.state)
            }
            return states
        }.value
        return PipelineObservation(center: center, candidates: candidates)
    }

    /// Every way the state breaks PN-S4: a message without exactly one notification identifier, one candidate and one
    /// add, delivered; the earlier notification delivered or added again; any add beyond those.
    var violations: [String] {
        var found: [String] = []
        let adds = center.adds
        for body in SyncScript.presented {
            let identifiers = Set(adds.filter { $0.request.content.body.contains(body) }.map(\.request.identifier))
            if identifiers.count != 1 {
                found.append("\(body): \(identifiers.count) notifications, candidates \(candidates[body] ?? [])")
            }
            for identifier in identifiers {
                let count = center.adds(of: identifier).count
                if count != 1 {
                    found.append("\(body): added \(count) times")
                }
                if !center.isDelivered(identifier) {
                    found.append("\(body): not delivered")
                }
            }
            if candidates[body]?.count != 1 {
                found.append("\(body): candidates \(candidates[body] ?? [])")
            }
        }
        let early = Set(adds.filter { $0.request.content.body.contains(SyncScript.early) }.map(\.request.identifier))
        if early.count != 1 {
            found.append("early: \(early.count) notifications")
        }
        for identifier in early {
            if center.adds(of: identifier).count != 1 {
                found.append("early: added \(center.adds(of: identifier).count) times")
            }
            if center.isDelivered(identifier) {
                found.append("early: still delivered after the receipt")
            }
        }
        if adds.count != SyncScript.presented.count + 1 {
            found.append("\(adds.count) adds in all")
        }
        return found
    }
}
