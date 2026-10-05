import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Random histories against the ground truth (DC 20.4): the incremental counts equal the counts the spec's
/// rules give for the history, and the ledger's withdrawals follow the same read position (C42, R1-B12).
@Suite(.scratchDirectory)
struct UnreadPropertyTests {
    /// Seeds of the random histories.
    static let seeds: [UInt64] = Array(1...16)
    /// Steps per history.
    static let steps = 40

    /// After every step of every random history (sync batches, limited batches with gaps, gap fills, own
    /// receipts naming placed and unplaced events, other users' receipts, late decryptions) the stored counts of
    /// the main timeline, each thread and the room total equal the ground truth computed from the script, and
    /// the stored rows equal a rebuild (C42). Weaker oracle: the ground truth is a model written from the spec's
    /// rules by Fabric's authors; the third-party differential against tuwunel's `unread_notifications` is the
    /// integration suite's.
    @Test(arguments: seeds)
    func unreadCountsEqualBruteForce(seed: UInt64) async throws {
        // Arrange
        var script = try await UnreadScript.start(seed: seed)
        var mismatches: [StepMismatch] = []

        // Act
        for step in 0..<Self.steps {
            try await script.step()
            let stored = try await script.storedShapes()
            let expected = script.expectedShapes()
            let audited = try await script.fixture.auditMatches(UnreadScript.room)
            if stored != expected || !audited {
                mismatches.append(StepMismatch(step: step, stored: stored, expected: expected, audited: audited))
            }
        }

        // Assert
        #expect(mismatches.isEmpty, "seed \(seed): \(mismatches.prefix(1))")
    }

    /// A ledger stub that withdraws a notifying candidate once `ReadPosition.effective` of its timeline reaches
    /// it never reopens a candidate, and after every step its open candidates per timeline equal the stored
    /// notify count of that timeline: the ledger withdraws exactly what the counts stop counting (R1-B12).
    @Test(arguments: seeds)
    func countsAndLedgerShareReadPosition(seed: UInt64) async throws {
        // Arrange
        var script = try await UnreadScript.start(seed: seed)
        var ledger = LedgerStub()
        var disagreements: [LedgerDisagreement] = []

        // Act
        for step in 0..<Self.steps {
            try await script.step()
            try await ledger.observe(script)
            let stored = try await script.storedShapes()
            let open = ledger.openCounts()
            let notify = stored.threads.mapValues(\.notify).merging([LedgerScope.main.key: stored.main.notify]) { $1 }
            let comparable = open.filter { $0.value > 0 }
            if comparable != notify.filter({ $0.value > 0 }) || ledger.reopened > 0 {
                disagreements.append(LedgerDisagreement(step: step, open: comparable, notify: notify, reopened: ledger.reopened))
            }
        }

        // Assert
        #expect(disagreements.isEmpty, "seed \(seed): \(disagreements.prefix(1))")
    }
}

/// One step whose counts disagreed with the ground truth.
struct StepMismatch: Sendable, CustomStringConvertible {
    /// The step.
    let step: Int
    /// What the store reported.
    let stored: ShapeSet
    /// What the model expected.
    let expected: ShapeSet
    /// Whether the stored rows equalled a rebuild.
    let audited: Bool

    /// A readable report.
    var description: String { "step \(step): stored \(stored) expected \(expected) audit \(audited)" }
}

/// One step where the ledger stub and the counts disagreed.
struct LedgerDisagreement: Sendable, CustomStringConvertible {
    /// The step.
    let step: Int
    /// Open candidates per timeline key.
    let open: [Int: Int]
    /// Stored notify counts per timeline key.
    let notify: [Int: Int]
    /// Candidates that reopened.
    let reopened: Int

    /// A readable report.
    var description: String { "step \(step): open \(open) notify \(notify) reopened \(reopened)" }
}

/// The timeline a candidate belongs to, keyed by its root index (`-1` for main in the comparison maps).
enum LedgerScope: Sendable, Hashable {
    /// Main.
    case main
    /// A thread by root index.
    case thread(Int)

    /// The comparison key.
    var key: Int {
        switch self {
        case .main: -1
        case .thread(let root): root
        }
    }
}

/// A minimal notification ledger: every placed notifying event of someone else is a candidate; a candidate is
/// withdrawn when the effective read position of its timeline, asked from the store, reaches its key.
struct LedgerStub {
    /// Candidates by server index, with their timeline and state.
    private var candidates: [Int: LedgerCandidate] = [:]
    /// Candidates that went from withdrawn back to open (must stay zero).
    private(set) var reopened = 0

    /// Adds new candidates and re-evaluates every candidate against the current read positions.
    mutating func observe(_ script: UnreadScript) async throws {
        let model = script.model
        for event in model.server where model.delivered.contains(event.index) && event.kind.counts && model.notifies(event) {
            if candidates[event.index] == nil {
                let scope: LedgerScope =
                    switch event.scope {
                    case .main: .main
                    case .thread(let root): .thread(root)
                    }
                candidates[event.index] = LedgerCandidate(scope: scope, state: .open)
            }
        }
        var positions: [LedgerScope: ReadPositionResult] = [:]
        for (index, candidate) in candidates.sorted(by: { $0.key < $1.key }) {
            let position: ReadPositionResult
            if let known = positions[candidate.scope] {
                position = known
            } else {
                let scope: TimelineScope =
                    switch candidate.scope {
                    case .main: .main
                    case .thread(let root): .thread(root: try await script.fixture.nid(try EventId("$e\(root)")))
                    }
                position = try await script.fixture.position(UnreadScript.room, scope: scope)
                positions[candidate.scope] = position
            }
            let key = try #require(try await script.fixture.orderKey(of: "$e\(index)"))
            let covered: Bool =
                switch position {
                case .beforeEverything: false
                case .at(let position): key <= position.key
                }
            switch (candidate.state, covered) {
            case (.open, true): candidates[index] = LedgerCandidate(scope: candidate.scope, state: .withdrawn)
            case (.withdrawn, false): reopened += 1
            case (.open, false), (.withdrawn, true): break
            }
        }
    }

    /// Open candidates per timeline key.
    func openCounts() -> [Int: Int] {
        candidates.values.filter { $0.state == .open }.reduce(into: [Int: Int]()) { $0[$1.scope.key, default: 0] += 1 }
    }
}

/// One candidate of the stub.
struct LedgerCandidate: Sendable {
    /// Its timeline.
    let scope: LedgerScope
    /// Open or withdrawn.
    let state: LedgerCandidateState
}

/// A candidate's state in the stub.
enum LedgerCandidateState: Sendable, Equatable {
    /// Shown.
    case open
    /// Withdrawn by the read position.
    case withdrawn
}
