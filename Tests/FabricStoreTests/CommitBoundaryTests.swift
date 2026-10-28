import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The generic crash points of every store write (DC 20.3): `store.beforeCommit` and `store.afterCommit` in the
/// fenced writer, `shared.<kind>.*` in shared databases and `lease.afterBump` in the acquirer, each carrying the file
/// it writes, armed per task through a `CrashScope` bound to the world's root.
@Suite(.scratchDirectory)
struct CommitBoundaryTests {
    /// A scope arming `fail` at every `store.beforeCommit` of world A, while 20 unscoped tasks commit to stores B..U
    /// under roots of their own, fails only A's commit: all 20 commit as usual and A records no fault.
    @Test func armedWorldLeavesTwentyUnscopedCommitsToOtherStoresUntouched() async throws {
        // Arrange
        let worldA = try StoreFixture.fresh()
        let writerA = try await worldA.writer(checkpoints: .manual)
        let others = try await Self.writersOfFreshStores(20)
        let rule = CrashScopeRule(name: "store.beforeCommit", match: .every, action: .fail)

        // Act
        let run = try await CrashPoints.withRules([rule], world: worldA.root.root) { scope in
            let own = await Self.outcome { try await writerA.insertProbe(label: "a") }
            let tasks = others.map { writer in Task.detached { try await writer.insertProbe(label: "other").commitSeq.value } }
            var sequences: [Int64] = []
            for task in tasks {
                sequences.append(try await task.value)
            }
            return ParallelRun(own: own, sequences: sequences, faults: scope.faults)
        }
        let labelsA = try await worldA.labels()
        await writerA.release()
        for writer in others {
            await writer.release()
        }

        // Assert
        #expect(run.own == .failed(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at store.beforeCommit"))))
        #expect(run.sequences == Array(repeating: 1, count: 20))
        #expect(run.faults.isEmpty)
        #expect(labelsA.isEmpty)
    }

    /// A detached task, which does not inherit the scope, committing to a store under A's root while A is live is one
    /// fault of A naming the store's first boundary; the commit itself is unaffected.
    @Test func unscopedDetachedCommitUnderTheRootIsExactlyOneFault() async throws {
        // Arrange
        let world = try StoreFixture.fresh()
        let writer = try await world.writer(checkpoints: .manual)

        // Act
        let run = try await CrashPoints.withRules([], world: world.root.root) { scope in
            let sequence = try await Task.detached { try await writer.insertProbe(label: "detached").commitSeq.value }.value
            return FaultRun(sequence: sequence, faults: scope.faults)
        }
        await writer.release()

        // Assert
        #expect(run.sequence == 1)
        #expect(run.faults == [.unscopedReach(CommitBoundary.store(.beforeCommit, file: world.store.paths.store))])
    }

    /// `fail` before `COMMIT` rolls the transaction back; `fail` after it leaves the commit in the file and keeps it
    /// off the change feed, as a kill at that instant would.
    @Test func failBeforeCommitRollsBackAndFailAfterCommitKeepsItUnpublished() async throws {
        // Arrange
        let world = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let subscription = feed.subscribe([.timeline])
        let writer = try await world.writer(feed: feed, checkpoints: .manual)
        let rules = [
            CrashScopeRule(name: "store.beforeCommit", match: .occurrence(1), action: .fail),
            CrashScopeRule(name: "store.afterCommit", match: .occurrence(1), action: .fail),
        ]

        // Act
        let outcomes = await CrashPoints.withRules(rules, world: world.root.root) { _ in
            [
                await Self.outcome { try await writer.insertProbe(label: "rolled back") },
                await Self.outcome { try await writer.insertProbe(label: "committed") },
            ]
        }
        let labels = try await world.labels()
        let published = subscription.drain()
        await writer.release()

        // Assert
        #expect(outcomes == [
            .failed(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at store.beforeCommit"))),
            .failed(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at store.afterCommit"))),
        ])
        #expect(labels == ["committed"])
        #expect(published.isEmpty)
    }

    /// A shared database opened and written inside a scope reaches `shared.<kind>.beforeCommit` and `afterCommit` in
    /// that world, including the schema steps of the open on its own thread, and a `fail` before the write's `COMMIT`
    /// rolls the write back.
    @Test func sharedDatabaseCommitsReachTheirKindsBoundariesInTheScope() async throws {
        // Arrange
        let root = try StoreFixture.fresh().root
        let url = root.agentStore
        let rule = CrashScopeRule(name: "shared.agentStatus.beforeCommit", match: .occurrence(3), action: .fail)

        // Act
        let run = try await CrashPoints.withRules([rule], world: root.root) { scope in
            let database = try await SharedDatabase.open(url, kind: .agentStatus, modules: try SchemaModuleSet([NoteModule.self]), profile: .agent).database
            let write = await Self.outcome { try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "lost") } }
            let notes = try await database.read { txn throws(StoreFailure) in try txn.query(NoteBodies.all, NoBindings()) }
            return SharedRun(write: write, notes: notes, listed: scope.boundaries.map(\.text), faults: scope.faults)
        }

        // Assert
        #expect(run.write == .failed(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at shared.agentStatus.beforeCommit"))))
        #expect(run.notes.isEmpty)
        #expect(run.listed == [
            "shared.agentStatus.beforeCommit#1", "shared.agentStatus.afterCommit#1",
            "shared.agentStatus.beforeCommit#2", "shared.agentStatus.afterCommit#2",
            "shared.agentStatus.beforeCommit#3",
        ])
        #expect(run.faults.isEmpty)
    }

    /// `fail` at `lease.afterBump`, reached on the acquirer's own thread, fails the acquisition and releases the lock
    /// with the generation already bumped: the next acquisition gets the generation after it.
    @Test func failAfterTheBumpReleasesTheLockWithTheGenerationBumped() async throws {
        // Arrange
        let world = try StoreFixture.fresh()
        let acquirer = world.acquirer()
        let rule = CrashScopeRule(name: "lease.afterBump", match: .every, action: .fail)

        // Act
        let failure = await CrashPoints.withRules([rule], world: world.root.root) { _ in
            await Self.acquisitionFailure(acquirer, world.store)
        }
        let lease = try await acquirer.acquire(world.store, as: .app, wait: .immediate)
        let generation = lease.generation.value

        // Assert
        #expect(failure == .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at lease.afterBump"))))
        #expect(generation == 2)
    }

    /// How `body` ended: committed, or the store failure it threw.
    private static func outcome<Value>(_ body: () async throws -> Value) async -> CommitOutcome {
        do {
            _ = try await body()
            return .committed
        } catch let failure as StoreFailure {
            return .failed(failure)
        } catch {
            return .unexpected(String(describing: error))
        }
    }

    /// Writers of `count` fresh stores, each under a root of its own, made concurrently.
    private static func writersOfFreshStores(_ count: Int) async throws -> [FencedWriter] {
        try await withThrowingTaskGroup(of: FencedWriter.self) { group in
            for _ in 0..<count {
                group.addTask { try await StoreFixture.fresh().writer(checkpoints: .manual) }
            }
            var writers: [FencedWriter] = []
            for try await writer in group {
                writers.append(writer)
            }
            return writers
        }
    }

    /// The failure of acquiring `store`, or nil when it was acquired.
    private static func acquisitionFailure(_ acquirer: FileLeaseAcquirer, _ store: StoreLocation) async -> OwnershipFailure? {
        do throws(OwnershipFailure) {
            _ = try await acquirer.acquire(store, as: .app, wait: .immediate)
            return nil
        } catch {
            return error
        }
    }
}

/// How one write ended.
private enum CommitOutcome: Equatable {
    /// It committed.
    case committed
    /// It threw this store failure.
    case failed(StoreFailure)
    /// It threw something else.
    case unexpected(String)
}

/// What the armed world and the 20 other stores saw.
private struct ParallelRun {
    /// World A's own write.
    let own: CommitOutcome
    /// The commit sequence of each other store's write.
    let sequences: [Int64]
    /// World A's faults.
    let faults: [CrashScopeFault]
}

/// An unscoped commit under the root.
private struct FaultRun {
    /// Its commit sequence.
    let sequence: Int64
    /// The world's faults.
    let faults: [CrashScopeFault]
}

/// A shared database's run inside a scope.
private struct SharedRun {
    /// The failed write.
    let write: CommitOutcome
    /// The notes afterwards.
    let notes: [String]
    /// The world's boundaries.
    let listed: [String]
    /// The world's faults.
    let faults: [CrashScopeFault]
}
