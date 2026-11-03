import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// Task-scoped crash points (DC 20.3, TESTING.md "Crash injection"): a `CrashScope` arms only its own tasks, counts
/// the world's reaches by name, halts and pauses in process, charges an out-of-scope store boundary to the world
/// whose root holds its file, and leaves the release build's constant `.proceed` and the environment format alone.
@Suite(.scratchDirectory)
struct CrashScopeTests {
    /// A scope arming `fail` on a point while 50 other tasks reach the same point at the same time (25 outside any
    /// scope, 25 in scopes of their own, as parallel tests are) changes none of their outcomes, and none of their
    /// reaches is counted in the armed world.
    @Test func armingInOneTaskNeverAffectsFiftyConcurrentTasks() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "armed")
        let rule = CrashScopeRule(name: "core.shared", match: .every, action: .fail)
        let others = try (0..<25).map { try CrashScope(world: TestScratch.newFolder(named: "other-\($0)")) }

        // Act
        let run = await CrashPoints.withRules([rule], world: root) { armed in
            let own = CrashPoint("core.shared").reach()
            let concurrent = await Self.reachFromDetachedTasks(scopes: others, unscoped: 25)
            return ArmedRun(own: own, concurrent: concurrent, armedCount: armed.occurrences(of: "core.shared"))
        }

        // Assert
        #expect(run.own == .fail)
        #expect(run.concurrent.count == 50)
        #expect(run.concurrent.allSatisfy { $0 == .proceed })
        #expect(run.armedCount == 1)
        #expect(others.map { $0.occurrences(of: "core.shared") } == Array(repeating: 1, count: 25))
    }

    /// Child tasks of a task group and unstructured `Task {}` inherit the scope, so a composition started inside a
    /// world reaches its points in that world.
    @Test func childAndUnstructuredTasksReachThePointInTheScope() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "inherit")
        let rule = CrashScopeRule(name: "core.inherited", match: .every, action: .fail)

        // Act
        let outcomes = await CrashPoints.withRules([rule], world: root) { scope in
            let child = await withTaskGroup(of: CrashPointOutcome.self) { group in
                group.addTask { CrashPoint("core.inherited").reach() }
                return await group.next()
            }
            let unstructured = await Task { CrashPoint("core.inherited").reach() }.value
            return InheritedRun(child: child, unstructured: unstructured, counted: scope.occurrences(of: "core.inherited"))
        }

        // Assert
        #expect(outcomes.child == .fail)
        #expect(outcomes.unstructured == .fail)
        #expect(outcomes.counted == 2)
    }

    /// A rule on the world's ordinal singles out one reach of a point that has no index of its own, and the scope lists
    /// every reach with its ordinal, which is how a crash matrix enumerates generic boundaries.
    @Test func occurrenceRuleSinglesOutTheWorldsSecondReach() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "ordinal")
        let rule = CrashScopeRule(name: "core.boundary", match: .occurrence(2), action: .fail)

        // Act
        let run = await CrashPoints.withRules([rule], world: root) { scope in
            let outcomes = (0..<3).map { _ in CrashPoint("core.boundary").reach() }
            return OrdinalRun(outcomes: outcomes, listed: scope.boundaries.map(\.text))
        }

        // Assert
        #expect(run.outcomes == [.proceed, .fail, .proceed])
        #expect(run.listed == ["core.boundary#1", "core.boundary#2", "core.boundary#3"])
    }

    /// A rule on a point's own index matches only that index, whatever the world's ordinal.
    @Test func indexRuleMatchesOnlyThePointsOwnIndex() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "index")
        let rule = CrashScopeRule(name: "core.segment", match: .index(1), action: .fail)

        // Act
        let outcomes = await CrashPoints.withRules([rule], world: root) { _ in
            [CrashPoint("core.segment", index: 0).reach(), CrashPoint("core.segment", index: 1).reach(), CrashPoint("core.segment").reach()]
        }

        // Assert
        #expect(outcomes == [.proceed, .fail, .proceed])
    }

    /// `halt` kills the world at its boundary: the handler runs exactly once with that boundary, and every later point
    /// of the world fails without being counted, so nothing the doomed tasks do afterwards proceeds.
    @Test func haltRunsTheHandlerOnceAndFailsEveryLaterPoint() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "halt")
        let kills = BoundaryLog()
        let rule = CrashScopeRule(name: "core.step", match: .occurrence(2), action: .halt)

        // Act
        let run = await CrashPoints.withRules([rule], world: root, onHalt: kills.record) { scope in
            let outcomes = [CrashPoint("core.step").reach(), CrashPoint("core.step").reach(), CrashPoint("core.step").reach(), CrashPoint("core.other").reach()]
            return HaltRun(outcomes: outcomes, listed: scope.boundaries.map(\.text), life: scope.life)
        }

        // Assert
        #expect(run.outcomes == [.proceed, .fail, .fail, .fail])
        #expect(kills.entries.map(\.text) == ["core.step#2"])
        #expect(run.listed == ["core.step#1", "core.step#2"])
        #expect(run.life == .halted(CrashBoundary(point: CrashPoint("core.step"), occurrence: 2)))
    }

    /// `observe` runs the observer at each matching reach with its boundary and lets the reach proceed: the world stays
    /// alive, every reach is counted, and a reach the rule does not match runs nothing.
    @Test func observeRunsTheObserverAtEachMatchingReachAndProceeds() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "observe")
        let seen = BoundaryLog()
        let rule = CrashScopeRule(name: "core.seen", match: .every, action: .observe(seen.record))

        // Act
        let run = await CrashPoints.withRules([rule], world: root) { scope in
            let outcomes = [CrashPoint("core.seen").reach(), CrashPoint("core.other").reach(), CrashPoint("core.seen", index: 3).reach()]
            return HaltRun(outcomes: outcomes, listed: scope.boundaries.map(\.text), life: scope.life)
        }

        // Assert
        #expect(run.outcomes == [.proceed, .proceed, .proceed])
        #expect(seen.entries.map(\.text) == ["core.seen#1", "core.seen(3)#2"])
        #expect(run.listed == ["core.seen#1", "core.other#1", "core.seen(3)#2"])
        #expect(run.life == .alive)
    }

    /// `pause` parks the reaching task at the point until the test releases it: the arrival, naming the boundary, comes
    /// before the reach returns, and after `release()` the reach returns `.proceed`. Both events feed one stream, so a
    /// reach that never parks (or never sees the scope) shows up as `returned` first instead of a wait that never ends.
    @Test func pauseParksTheReachUntilReleased() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "pause")
        let pause = CrashPause()
        let rule = CrashScopeRule(name: "core.parked", match: .every, action: .pause(pause))
        let (events, sink) = AsyncStream.makeStream(of: PauseEvent.self)

        // Act
        let run = await CrashPoints.withRules([rule], world: root) { _ in
            let reaching = Task {
                let outcome = CrashPoint("core.parked").reach()
                sink.yield(.returned)
                return outcome
            }
            Task { sink.yield(.arrived(await pause.arrival().text)) }
            var iterator = events.makeAsyncIterator()
            let first = await iterator.next()
            pause.release()
            return PauseRun(first: first, outcome: await reaching.value)
        }

        // Assert
        #expect(run.first == .arrived("core.parked#1"))
        #expect(run.outcome == .proceed)
    }

    /// Abandoning a world is the death of the process it stands for: a reach parked at a pause of the world fails once
    /// it is let go (the abandon lets every pause of the scope go), every later reach fails without being counted, and
    /// the world reads `abandoned`.
    @Test func abandonFailsAParkedReachAndEveryLaterPoint() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "abandon")
        let pause = CrashPause()
        let scope = CrashScope(world: root, rules: [CrashScopeRule(name: "core.parked", match: .every, action: .pause(pause))])
        let reaching = Task { await CrashPoints.withScope(scope) { CrashPoint("core.parked").reach() } }
        let arrival = await pause.arrival()

        // Act
        scope.abandon()
        let parked = await reaching.value
        let later = await CrashPoints.withScope(scope) { [CrashPoint("core.parked").reach(), CrashPoint("core.other").reach()] }

        // Assert
        #expect(arrival.text == "core.parked#1")
        #expect(parked == .fail)
        #expect(later == [.fail, .fail])
        #expect(scope.boundaries.map(\.text) == ["core.parked#1"])
        #expect(scope.life == .abandoned)
        #expect(pause.isReleased)
    }

    /// The locks a world's tasks hold are released the instant the world is abandoned, each once: a lock its holder
    /// released before stays released and is not counted as held, and a lock taken after the abandon is released at once.
    @Test func abandonReleasesTheLocksTheWorldHoldsAndEveryLaterOneAtOnce() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "abandon-locks")
        let scope = CrashScope(world: root)
        let kept = CountedLock()
        let returned = CountedLock()
        await CrashPoints.withScope(scope) {
            CrashPoints.scope?.hold(kept)
            CrashPoints.scope?.hold(returned)
        }
        returned.releaseWithWorld()
        let heldBefore = scope.heldLocks

        // Act
        scope.abandon()
        let late = CountedLock()
        scope.hold(late)

        // Assert
        #expect(heldBefore == 1)
        #expect(scope.heldLocks == 0)
        #expect(kept.releases == 1)
        #expect(returned.releases == 1)
        #expect(late.releases == 1)
    }

    /// A store boundary reached by a detached task, which lost the scope, is charged as one fault to the live world
    /// whose root holds its file and to no other world; a file under no live root, a scoped reach and a reach after the
    /// world ended record nothing.
    @Test func unscopedReachUnderAWorldRootIsAFaultOfThatWorldOnly() async throws {
        // Arrange
        let rootA = try TestScratch.newFolder(named: "world-a")
        let rootB = try TestScratch.newFolder(named: "world-b")
        let elsewhere = try TestScratch.newFolder(named: "elsewhere")
        let inA = CrashPoint("store.beforeCommit", writing: rootA.appending(path: "accounts/x/store.sqlite"))
        let laterInA = CrashPoint("store.beforeCommit", writing: rootA.appending(path: "accounts/y/store.sqlite"))
        let outside = CrashPoint("store.beforeCommit", writing: elsewhere.appending(path: "store.sqlite"))
        let worldB = CrashScope(world: rootB)

        // Act
        let worldA = await CrashPoints.withScope(worldB) {
            await CrashPoints.withRules([], world: rootA) { scope in
                _ = inA.reach()
                await Task.detached { _ = inA.reach(); _ = outside.reach() }.value
                return scope
            }
        }
        await Task.detached { _ = laterInA.reach() }.value

        // Assert
        #expect(worldA.faults == [.unscopedReach(inA)])
        #expect(worldB.faults.isEmpty)
    }

    /// The release build's reach is a constant `.proceed`: inside a scope that arms `halt` on the point, it neither
    /// fails, nor runs the handler, nor counts the point.
    @Test func releaseReachIsAConstantProceed() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "release")
        let kills = BoundaryLog()
        let rule = CrashScopeRule(name: "core.release", match: .every, action: .halt)

        // Act
        let run = await CrashPoints.withRules([rule], world: root, onHalt: kills.record) { scope in
            ReleaseRun(outcome: CrashPoint("core.release").reach(in: .release), counted: scope.occurrences(of: "core.release"))
        }

        // Assert
        #expect(run.outcome == .proceed)
        #expect(run.counted == 0)
        #expect(kills.entries.isEmpty)
    }

    /// The environment format is unchanged: `fail` and `terminate` parse as before, while the in-process actions
    /// `halt` and `pause` are refused, so a spawned process can never be armed with them.
    @Test func environmentFormatRefusesTheInProcessActions() throws {
        // Arrange
        let text = "core.env(2)=fail,core.kill"

        // Act
        let rules = try CrashPoints.parse(text)

        // Assert
        #expect(
            rules == [
                CrashPointRule(name: "core.env", index: .exactly(2), action: .fail),
                CrashPointRule(name: "core.kill", index: .any, action: .terminate),
            ])
        #expect(throws: CrashPointRuleError.malformed("core.env=halt")) { try CrashPoints.parse("core.env=halt") }
        #expect(throws: CrashPointRuleError.malformed("core.env=pause")) { try CrashPoints.parse("core.env=pause") }
    }

    /// Reaches `core.shared` from 50 detached tasks at once: one in each of `scopes`, and `unscoped` outside any scope.
    private static func reachFromDetachedTasks(scopes: [CrashScope], unscoped: Int) async -> [CrashPointOutcome] {
        let scoped = scopes.map { scope in
            Task.detached { await CrashPoints.withScope(scope) { CrashPoint("core.shared").reach() } }
        }
        let bare = (0..<unscoped).map { _ in Task.detached { CrashPoint("core.shared").reach() } }
        var outcomes: [CrashPointOutcome] = []
        for task in scoped + bare {
            outcomes.append(await task.value)
        }
        return outcomes
    }
}

/// What the armed task and the concurrent tasks saw.
private struct ArmedRun {
    /// The armed task's own outcome.
    let own: CrashPointOutcome
    /// The other tasks' outcomes.
    let concurrent: [CrashPointOutcome]
    /// The armed world's count of the point.
    let armedCount: Int
}

/// What inherited reaches saw.
private struct InheritedRun {
    /// The task-group child's outcome.
    let child: CrashPointOutcome?
    /// The unstructured task's outcome.
    let unstructured: CrashPointOutcome
    /// The world's count of the point.
    let counted: Int
}

/// Outcomes and the listed boundaries of an ordinal rule.
private struct OrdinalRun {
    /// One outcome per reach.
    let outcomes: [CrashPointOutcome]
    /// The scope's boundaries as text.
    let listed: [String]
}

/// What a halted world saw.
private struct HaltRun {
    /// One outcome per reach.
    let outcomes: [CrashPointOutcome]
    /// The scope's boundaries as text.
    let listed: [String]
    /// The world's life afterwards.
    let life: CrashWorldLife
}

/// What a paused reach saw.
private struct PauseRun {
    /// The first event of the pause test: the arrival or the reach's return.
    let first: PauseEvent?
    /// The reach's outcome after the release.
    let outcome: CrashPointOutcome
}

/// One event of the pause test.
private enum PauseEvent: Sendable, Equatable {
    /// `arrival()` resumed with this boundary.
    case arrived(String)
    /// The reach returned.
    case returned
}

/// What a release-build reach saw.
private struct ReleaseRun {
    /// The outcome.
    let outcome: CrashPointOutcome
    /// The world's count of the point.
    let counted: Int
}

/// The boundaries a halt handler was called with.
private final class BoundaryLog: Sendable {
    /// The calls, in order.
    private let calls = Mutex<[CrashBoundary]>([])

    /// Records one call.
    @Sendable func record(_ boundary: CrashBoundary) {
        calls.withLock { $0.append(boundary) }
    }

    /// The calls so far.
    var entries: [CrashBoundary] {
        calls.withLock { $0 }
    }
}

/// A lock a world holds, counting the releases that let it go (a second release does nothing, as a lock file's).
private final class CountedLock: WorldHeldLock {
    /// Whether it is held and how many releases let it go.
    private let state = Mutex(CountedLockState())

    /// Whether nobody released it yet.
    var isHeldInWorld: Bool {
        state.withLock { $0.held }
    }

    /// The releases that let it go: 0 or 1.
    var releases: Int {
        state.withLock { $0.releases }
    }

    /// Lets it go once.
    func releaseWithWorld() {
        state.withLock { state in
            guard state.held else {
                return
            }
            state.held = false
            state.releases += 1
        }
    }
}

/// What a `CountedLock` holds.
private struct CountedLockState {
    /// Whether nobody released it yet.
    var held = true
    /// The releases that let it go.
    var releases = 0
}
