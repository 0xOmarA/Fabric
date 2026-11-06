import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// Crash worlds (docs/TESTING.md "Crash injection", DC 20.3, CR-W13-32): a `halt` kills an incarnation at a boundary,
/// the root is cloned at that instant, nothing the doomed incarnation does afterwards reaches its successor or the
/// doubles that outlive it, its tasks are cancelled and awaited, and the successor opens the clone on the same path.
@Suite(.scratchDirectory)
struct CrashWorldTests {
    /// A kill right after a commit keeps that commit; a later write through the writer and a raw SQLite write on the
    /// store file, both made by the doomed incarnation after the kill, never reach the successor.
    @Test func writesAfterTheKillNeverReachTheSuccessor() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let halt = CrashScopeRule(name: "store.afterCommit", match: .occurrence(1), action: .halt)

        // Act
        let killed = try await world.run(rules: [halt]) { process in
            let writer = try await fixture.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            let raw = try SQLiteConnection(path: fixture.store.paths.store.path(percentEncoded: false), mode: .existingOnly)
            defer { raw.close() }
            _ = try? await writer.insertProbe(label: "committed before the kill")
            _ = try? await writer.insertProbe(label: "through the writer after the kill")
            try? raw.execute("INSERT INTO probe_item (room, label, amount) VALUES ('!probe:example.org', 'raw after the kill', 1)")
        }
        let labels = try await fixture.labels()

        // Assert
        #expect(killed.end == .killed(CrashBoundary(point: CommitBoundary.store(.afterCommit, file: fixture.store.paths.store), occurrence: 1)))
        #expect(labels == ["committed before the kill"])
    }

    /// A kill at the second transaction's `store.beforeCommit`, inside its BEGIN..COMMIT, leaves the successor the
    /// state before that transaction, even though the doomed incarnation goes on writing raw rows afterwards.
    @Test func aKillInsideTheTransactionLeavesThePreTransactionState() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let halt = CrashScopeRule(name: "store.beforeCommit", match: .occurrence(2), action: .halt)

        // Act
        let killed = try await world.run(rules: [halt]) { process in
            let writer = try await fixture.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            let raw = try SQLiteConnection(path: fixture.store.paths.store.path(percentEncoded: false), mode: .existingOnly)
            defer { raw.close() }
            _ = try? await writer.insertProbe(label: "first")
            _ = try? await writer.insertProbe(label: "second, killed before its COMMIT")
            try? raw.execute("INSERT INTO probe_item (room, label, amount) VALUES ('!probe:example.org', 'raw after the kill', 1)")
        }
        let labels = try await fixture.labels()

        // Assert
        #expect(killed.end == .killed(CrashBoundary(point: CommitBoundary.store(.beforeCommit, file: fixture.store.paths.store), occurrence: 2)))
        #expect(labels == ["first"])
    }

    /// The doomed incarnation never releases its writer, as a killed process never does; the successor still acquires
    /// the store's lease, with the generation after the one the doomed acquisition committed.
    @Test func theSuccessorAcquiresTheLease() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let halt = CrashScopeRule(name: "store.afterCommit", match: .occurrence(1), action: .halt)
        let doomed = try await world.run(rules: [halt]) { _ in
            let writer = try await fixture.writer(checkpoints: .manual)
            _ = try? await writer.insertProbe(label: "one")
            return writer
        }

        // Act
        let successor = try await world.run { _ throws(OwnershipFailure) in
            let lease = try await fixture.acquirer().acquire(fixture.store, as: .app, wait: .immediate)
            return lease.generation.value
        }
        if case .success(let writer) = doomed.outcome {
            await writer.release()
        }

        // Assert
        #expect(doomed.end != .survived)
        #expect(try successor.outcome.get() == 2)
        #expect(successor.end == .survived)
    }

    /// At the kill the body is cancelled at once, a spawned task waiting on a signal ends through its cancellation
    /// before the run returns, and a task the dead incarnation spawns afterwards never starts.
    @Test func theKillCancelsTheIncarnationsTasksAndADeadOneStartsNone() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let halt = CrashScopeRule(name: "store.beforeCommit", match: .occurrence(1), action: .halt)
        let events = Mutex<[String]>([])

        // Act
        let killed = try await world.run(rules: [halt]) { process in
            let writer = try await fixture.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            let never = WakeSignal()
            process.spawn("waiter") {
                await never.wait(since: never.generation)
                events.withLock { $0.append("waiter ended, cancelled: \(Task.isCancelled)") }
            }
            _ = try? await writer.insertProbe(label: "killed")
            events.withLock { $0.append("body cancelled: \(Task.isCancelled)") }
            process.spawn("after the kill") { events.withLock { $0.append("started after the kill") } }
        }

        // Assert
        #expect(killed.end != .survived)
        #expect(events.withLock { $0 }.sorted() == ["body cancelled: true", "waiter ended, cancelled: true"])
    }

    /// The Keychain outlives the kill: a write the dead incarnation makes after it is dropped and counted, and the
    /// successor's write lands.
    @Test func aWriteAfterTheKillToADoubleThatOutlivesItIsDroppedAndTheSuccessorsLands() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let keychain = MemoryKeychain()
        let item = MemoryKeychainItem(service: "app.fabric.test.crash.account", account: fixture.account.rawValue)
        let halt = CrashScopeRule(name: "store.afterCommit", match: .occurrence(1), action: .halt)

        // Act
        let killed = try await world.run(rules: [halt]) { process in
            let writer = try await fixture.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            _ = try? await writer.insertProbe(label: "one")
            return keychain.add(item, value: SecretBytes([1]))
        }
        let successor = try await world.run { _ in keychain.add(item, value: SecretBytes([2])) }

        // Assert
        #expect(try killed.outcome.get() == .interactionNotAllowed)
        #expect(successor.outcome.get() == .success)
        #expect(keychain.value(of: item) == [2])
        #expect(keychain.droppedCalls == 1)
    }

    /// `CrashWorld.current` is the incarnation of the calling task's scope, also on a thread the scope is carried to
    /// with `CrashPoints.bound`, and it is dead from the kill on; outside every world there is none.
    @Test func currentFollowsTheScopeAcrossABoundThreadHop() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let halt = CrashScopeRule(name: "store.afterCommit", match: .occurrence(1), action: .halt)

        // Act
        let killed = try await world.run(rules: [halt]) { process in
            let writer = try await fixture.writer(checkpoints: .manual)
            process.onEnd { await writer.release() }
            let before = await Self.onThreadOfItsOwn(CrashPoints.bound { CrashWorld.current?.isAlive })
            _ = try? await writer.insertProbe(label: "one")
            let after = await Self.onThreadOfItsOwn(CrashPoints.bound { CrashWorld.current?.isAlive })
            let unbound = await Self.onThreadOfItsOwn { CrashWorld.current?.isAlive }
            return [before, after, unbound]
        }

        // Assert
        #expect(try killed.outcome.get() == [true, false, nil])
        #expect(CrashWorld.current?.isAlive == nil)
    }

    /// Once a run returned, its incarnation keeps nothing its end actions captured, even while a task it left parked for
    /// good still carries its scope, whose halt handler holds the incarnation's life: what a simulated process's end
    /// closes (its runtime, its registry) is never kept reachable through such a task (CR-W13-112).
    @Test func anEndedIncarnationKeepsNothingItsEndActionsCapturedWhileATaskItLeftParkedLives() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let world = try CrashWorld(root: fixture.root.root)
        let release = WakeSignal()
        let witness = EndWitness()

        // Act
        let run = try await world.run { process in
            let captured = EndCapture()
            witness.watch(captured)
            process.onEnd { withExtendedLifetime(captured) {} }
            let since = release.generation
            return Activity.untracked.root("test.parkedForGood") { await release.wait(since: since) }
        }
        let parked = run.outcome.get()
        let keptAfterTheRun = witness.isAlive
        release.notify()
        await parked.value

        // Assert
        #expect(keptAfterTheRun == false)
    }

    /// The answer of `work`, run on a thread of its own (which a task-local value does not follow).
    private static func onThreadOfItsOwn(_ work: @escaping @Sendable () -> Bool?) async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            Thread { continuation.resume(returning: work()) }.start()
        }
    }
}

/// What an end action captures, standing for a simulated process's runtime and stores.
private final class EndCapture: Sendable {}

/// Holds an `EndCapture` weakly, to tell whether anything still keeps it.
private final class EndWitness: Sendable {
    /// The capture, held weakly.
    private let reference = Mutex(WeakCapture())

    /// Watches `capture` without keeping it.
    func watch(_ capture: EndCapture) {
        reference.withLock { $0.capture = capture }
    }

    /// Whether something still keeps the capture.
    var isAlive: Bool {
        reference.withLock { $0.capture != nil }
    }
}

/// A weak reference to an `EndCapture`.
private struct WeakCapture {
    /// The capture, while something keeps it.
    weak var capture: EndCapture?
}
