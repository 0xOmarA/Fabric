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
    /// Response A (ten messages in four rooms and the account's receipt at an earlier, delivered message) arrives in
    /// two segments and a regular pass presents it; response B (ten more) arrives and the yielding owner's last pass,
    /// called directly, presents it. Each phase is one owner's operation, the second's owner taking over from the
    /// first's: killed at every sync point, every store commit, every `notify.*` point of its pass
    /// (`afterDecisionBeforeAdd`, `afterRemoveBeforePassEnd`, `afterAddBeforeRecord(k)`, and `midLastPass` in the last
    /// pass) and after every add the center recorded (`center.afterAdd`), and again at the successor's first boundary
    /// of the same name, the last successor leaves each of the twenty messages with one candidate and one add,
    /// delivered, its presented row recorded at its revision (a row a killed owner added unrecorded is recorded
    /// without a second add), no row pending, and the earlier notification removed, its row withdrawn and never added
    /// again. Everything an owner leaves lies under the root, so each phase's matrix images the root at every boundary
    /// of one run instead of killing one run per boundary (CR-W13-65).
    @Test(arguments: PipelinePhase.allCases)
    func notificationMatrixPresentsEachMessageOnceAtEveryBoundary(of phase: PipelinePhase) async throws {
        // Arrange
        let scenario = PipelineScenario(phase: phase)

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, observation in observation.violations }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(Self.reaches(of: "notify.afterAddBeforeRecord", in: report) == 10)
        #expect(Self.reaches(of: "center.afterAdd", in: report) == 10)
        #expect(Self.reaches(of: "notify.afterDecisionBeforeAdd", in: report) == 1)
        #expect(Self.reaches(of: "notify.afterRemoveBeforePassEnd", in: report) == 1)
        #expect(Self.reaches(of: "notify.midLastPass", in: report) == phase.lastPassMiddles)
        #expect(Self.reaches(of: "sync.afterCommitBeforePublish", in: report) == 1)
        #expect(Self.reaches(of: "sync.afterSegment", in: report) == phase.segments)
        #expect(report.cases.count > report.boundaries.count)
    }

    /// How often the operation reached points named `name`.
    private static func reaches(of name: String, in report: CrashMatrixReport) -> Int {
        report.boundaries.filter { $0.point.name == name }.count
    }
}

/// The part of PN-S4's history one matrix kills; the other part is its seed or its recovery.
enum PipelinePhase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Response A in two segments and the regular pass that presents it and withdraws the earlier message.
    case firstResponse
    /// Response B in one segment and the yielding owner's last pass, by an owner that took over after the first.
    case secondResponse

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The segments the phase's response is applied in, under the owner's budget of two rooms per segment.
    var segments: Int {
        switch self {
        case .firstResponse: 2
        case .secondResponse: 1
        }
    }

    /// How often the phase reaches the middle of a last pass.
    var lastPassMiddles: Int {
        switch self {
        case .firstResponse: 0
        case .secondResponse: 1
        }
    }
}

/// PN-S4's operation and recovery over `PipelineOwner` for one phase. The seed holds the four rooms and the earlier
/// message, delivered, and, before the second phase, response A presented.
struct PipelineScenario: CrashScenario {
    /// The phase the matrix kills.
    let phase: PipelinePhase

    /// Everything an owner leaves for the next lies under the root: the store and the center's journal; each
    /// incarnation builds its own server, clocks and keys.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// The points the operation must reach in its scope.
    var namedPoints: [String] {
        let shared = [
            "sync.afterParse", "sync.beforeCommit", "sync.afterSegment", "sync.afterCommitBeforePublish", "notify.afterDecisionBeforeAdd",
            "notify.afterRemoveBeforePassEnd", "notify.afterAddBeforeRecord", "center.afterAdd",
        ]
        switch phase {
        case .firstResponse: return shared
        case .secondResponse: return shared + ["notify.midLastPass"]
        }
    }

    /// The store, the rooms' initial sync, `early` and the pass that delivers it; before the second phase, response A
    /// and the pass that presents it.
    func seed(_ root: URL) async throws {
        try await PipelineOwner.createStore(at: root)
        let owner = try await PipelineOwner.open(root, answering: [.initial, .s0])
        try await owner.sync(until: .s1)
        try await owner.passesUntilQuiet()
        await owner.release()
        if case .secondResponse = phase {
            let first = try await PipelineOwner.open(root, answering: [.s1])
            try await first.sync(until: .s2)
            try await first.passesUntilQuiet()
            await first.release()
        }
    }

    /// The first phase: response A and a regular pass. The second: response B and the yielding owner's last pass.
    func operate(_ process: CrashProcess) async throws {
        switch phase {
        case .firstResponse:
            let owner = try await PipelineOwner.open(process.incarnation.root, answering: [.s1])
            process.onEnd { await owner.release() }
            try await owner.sync(until: .s2)
            try alive(process)
            try await owner.reconciler.pass()
        case .secondResponse:
            let owner = try await PipelineOwner.open(process.incarnation.root, answering: [.s2])
            process.onEnd { await owner.release() }
            try await owner.sync(until: .s3)
            try alive(process)
            await owner.reconciler.finalPass()
        }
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

/// What a successor left: the center's journal, the ledger's candidates of the script's messages and every presented
/// row.
struct PipelineObservation: Sendable {
    /// The center's state.
    let center: CenterState
    /// The candidates' states of each presented message's event, by body.
    let candidates: [String: [CandidateState]]
    /// Every presented row, by identifier.
    let rows: [NotificationIdentifier: PresentedRow]

    /// Reads the observation through `owner`.
    static func read(_ owner: PipelineOwner) async throws -> PipelineObservation {
        let center = try owner.center.state()
        let rooms = try SyncScript.rooms.map { try RoomId($0) }
        let rows = try await owner.readers.read { snapshot throws(StoreFailure) in try LedgerInspection.presented(in: snapshot) }.value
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
        return PipelineObservation(center: center, candidates: candidates, rows: Dictionary(uniqueKeysWithValues: rows.map { ($0.identifier, $0) }))
    }

    /// Every way the state breaks PN-S4: a message without exactly one notification identifier, one candidate and one
    /// add, delivered, whose presented row is not recorded as delivered at the revision it was decided at (the rows a
    /// killed owner added before it could record them are recorded by a successor without a second add); the earlier
    /// notification delivered, added again or its row not withdrawn; a presented row still pending; any add beyond
    /// those.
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
                switch rows[identifier] {
                case .none:
                    found.append("\(body): no presented row")
                case .some(let row) where row.state != .delivered || row.added?.revision != row.revision:
                    found.append("\(body): row \(row.state) at revision \(row.revision), recorded add \(row.added.map { String($0.revision) } ?? "none")")
                case .some:
                    break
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
            if rows[identifier]?.state != .withdrawn {
                found.append("early: row \(rows[identifier].map { String(describing: $0.state) } ?? "missing"), not withdrawn")
            }
        }
        let pending = rows.values.filter { $0.state == .pending }.map(\.identifier.rawValue).sorted()
        if !pending.isEmpty {
            found.append("rows still pending: \(pending)")
        }
        if adds.count != SyncScript.presented.count + 1 {
            found.append("\(adds.count) adds in all")
        }
        return found
    }
}
