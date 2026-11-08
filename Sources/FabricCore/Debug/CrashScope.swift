package import Foundation
internal import Synchronization

/// The crash-point arming of one simulated process, bound to the tasks that run it (DC 20.3, TESTING.md "Crash
/// injection").
///
/// A crash test used to arm points process-wide, so every test that reached the same point in parallel was hit
/// too and crash tests had to run alone. A scope instead arms only the tasks inside `CrashPoints.withRules`, and
/// child tasks inherit it, so 50 tests can arm the same point at once without touching each other. The scope
/// owns its *world*: the root folder of the stores it simulates. It counts every point its tasks reach, by name,
/// so a boundary that has no index of its own (`store.beforeCommit`) still has an ordinal within the world, and the
/// counted list is what a crash matrix enumerates. A reach of a store boundary under the world's root from a task
/// that lost the scope (a dispatch hop, a detached task) is recorded as a fault of the world instead of passing
/// silently.
///
/// Actions are `fail` (the caller throws its injected failure), `halt` (the world dies: the scope's halt handler
/// runs once, at that instant, and every later point of the world fails), `observe` (the reaching thread runs the
/// rule's observer at that instant and goes on: a crash matrix images the world there without killing it) and
/// `pause` (the reaching thread parks until the test releases the pause). None of them can be parsed from `FABRIC_CRASH_POINTS`, and `terminate`
/// cannot be armed in a scope, so a scoped test can never kill the test process.
///
/// A scope can also be *abandoned* (`abandon()`), which is how an in-process rig member stands for a process that is
/// gone: every later point fails, a point parked at a pause fails once it is let go, every lock file the world's
/// tasks hold (`hold(_:)`, debug builds) is released at that instant, as the kernel releases the locks of a process that
/// died, and the lock code gives back any lock a task of the world takes afterwards (`ENOLCK`), so a dead world never
/// fences anyone. A `halt` keeps its locks to the code's own failure path, since a crash matrix images the files instead.
///
/// ```swift
/// try await CrashPoints.withRules([CrashScopeRule(name: "store.beforeCommit", match: .occurrence(2), action: .fail)], world: root) { scope in
///     try await scenario.run()
///     #expect(scope.faults.isEmpty)
/// }
/// ```
package final class CrashScope: Sendable {
    /// The root folder of the stores this scope simulates.
    package let world: URL
    /// The world's root as path components, compared with a boundary's file without allocating per reach.
    private let worldComponents: [String]
    /// What runs once when a `halt` rule matches: the crash world's kill (clone the root, drop later effects).
    private let halt: @Sendable (CrashBoundary) -> Void
    /// The rules, counters, reached boundaries and faults.
    private let state: Mutex<CrashScopeState>

    /// A scope over the stores under `world`, arming `rules`; `onHalt` runs at the instant a `halt` rule matches.
    package init(world: URL, rules: [CrashScopeRule] = [], onHalt: @escaping @Sendable (CrashBoundary) -> Void = { _ in }) {
        self.world = world.standardizedFileURL
        worldComponents = world.standardizedFileURL.pathComponents
        halt = onHalt
        state = Mutex(CrashScopeState(rules: rules))
    }

    /// Adds `rule` last; the last matching rule wins, as in the environment format.
    package func arm(_ rule: CrashScopeRule) {
        state.withLock { $0.rules.append(rule) }
    }

    /// Removes every rule whose name is `name`.
    package func disarm(name: String) {
        state.withLock { $0.rules.removeAll { $0.name == name } }
    }

    /// Every point the scope's tasks reached while the world was alive, in reach order, with its world ordinal.
    package var boundaries: [CrashBoundary] {
        state.withLock { $0.reached }
    }

    /// The out-of-scope reaches of store boundaries under the world's root, one per file written.
    package var faults: [CrashScopeFault] {
        state.withLock { $0.faults }
    }

    /// Whether a `halt` rule killed the world, and where, or whether the world was abandoned.
    package var life: CrashWorldLife {
        state.withLock { $0.life }
    }

    /// Records `lock`, a lock file one of the world's tasks has just taken, so that abandoning the world releases it;
    /// the scope keeps it weakly, so a lock its holder let go of normally is simply gone. A lock taken in a world that
    /// is already abandoned is released at once, as a process that is gone holds nothing.
    package func hold(_ lock: some WorldHeldLock) {
        let abandoned = state.withLock { state -> Bool in
            guard case .abandoned = state.life else {
                state.held.removeAll { $0.lock == nil }
                state.held.append(WeakHeldLock(lock: lock))
                return false
            }
            return true
        }
        if abandoned {
            lock.releaseWithWorld()
        }
    }

    /// The lock files the world's tasks hold now, as `hold(_:)` recorded them and their holders have not released.
    package var heldLocks: Int {
        state.withLock { state in state.held.count(where: { $0.lock?.isHeldInWorld ?? false }) }
    }

    /// Abandons the world, as the death of the process it stands for: every later point fails, every pause armed in the
    /// scope is let go (a point parked there fails), and every lock file the world holds is released now. A halted
    /// world stays halted and still releases its locks. Abandoning twice does nothing more.
    package func abandon() {
        let ending = state.withLock { state -> AbandonedWorld in
            if case .alive = state.life {
                state.life = .abandoned
            }
            defer { state.held = [] }
            return AbandonedWorld(pauses: state.rules.compactMap(\.pause), locks: state.held.compactMap(\.lock))
        }
        for pause in ending.pauses {
            pause.release()
        }
        for lock in ending.locks {
            lock.releaseWithWorld()
        }
    }

    /// How many times the world reached a point named `name`.
    package func occurrences(of name: String) -> Int {
        state.withLock { $0.counts[name, default: 0] }
    }

    /// Whether `file` lies under the world's root.
    package func owns(_ file: URL) -> Bool {
        let components = file.standardizedFileURL.pathComponents
        return components.count > worldComponents.count && components.starts(with: worldComponents)
    }

    /// Reaches `point` in this world: counts it, then applies the last matching rule. A dead world fails every
    /// point without counting it, so nothing its doomed tasks do after the kill proceeds.
    func reach(_ point: CrashPoint) -> CrashPointOutcome {
        let step = state.withLock { $0.step(point) }
        switch step {
        case .proceed:
            return .proceed
        case .fail, .dead:
            return .fail
        case .halt(let boundary):
            halt(boundary)
            return .fail
        case .observe(let observer, let boundary):
            observer(boundary)
            return .proceed
        case .pause(let pause, let boundary):
            pause.park(at: boundary)
            return life == .alive ? .proceed : .fail
        }
    }

    /// Records an out-of-scope reach of `point`, whose file lies under the world's root: once per file, naming the
    /// first point reached, so one unscoped commit (its `beforeCommit` and `afterCommit`) is one fault.
    func recordFault(_ point: CrashPoint) {
        state.withLock { state in
            guard !state.faults.contains(where: { $0.file == point.file }) else {
                return
            }
            state.faults.append(.unscopedReach(point))
        }
    }
}

/// One reach of a point within a world: the point and its ordinal among the world's reaches of that name.
package struct CrashBoundary: Sendable, Hashable {
    /// The point, with the file it writes when it is a store boundary.
    package let point: CrashPoint
    /// 1 for the world's first reach of a point with this name, 2 for the second, and so on.
    package let occurrence: Int

    /// A boundary.
    package init(point: CrashPoint, occurrence: Int) {
        self.point = point
        self.occurrence = occurrence
    }

    /// The boundary as a matrix reports it: `name#k`, or `name(i)#k` for an indexed point.
    package var text: String {
        "\(point.text)#\(occurrence)"
    }
}

/// Whether a scope's world is still alive.
package enum CrashWorldLife: Sendable, Hashable {
    /// No `halt` rule has matched and nobody abandoned the world.
    case alive
    /// A `halt` rule matched at this boundary; every later point fails.
    case halted(CrashBoundary)
    /// The world was abandoned (`CrashScope.abandon()`): the process it stands for is gone, every later point fails.
    case abandoned
}

/// A lock file a crash world's task holds (an `owner.lock` lease, a role lock), recorded with `CrashScope.hold(_:)` so
/// that abandoning the world releases it as the kernel releases the locks of a dead process.
///
/// ```swift
/// #if DEBUG
///     CrashPoints.scope?.hold(descriptor)
/// #endif
/// ```
package protocol WorldHeldLock: AnyObject, Sendable {
    /// Whether the lock is still held: its holder has not released it.
    var isHeldInWorld: Bool { get }
    /// Unlocks and closes the file once, as its holder's own release does; a later release by the holder does nothing.
    func releaseWithWorld()
}

/// Something a world recorded that makes its crash test unsound.
package enum CrashScopeFault: Sendable, Hashable {
    /// A store boundary under the world's root was reached by a task outside any scope: the scope did not
    /// propagate to that task, so an armed rule could not have fired there.
    case unscopedReach(CrashPoint)

    /// The file the fault is about.
    var file: CrashPointFile {
        switch self {
        case .unscopedReach(let point): point.file
        }
    }
}

/// One rule of a scope.
package struct CrashScopeRule: Sendable {
    /// The point name to match.
    package let name: String
    /// Which reaches of the point match.
    package let match: CrashScopeMatch
    /// What a matching reach does.
    package let action: CrashScopeAction

    /// A rule.
    package init(name: String, match: CrashScopeMatch, action: CrashScopeAction) {
        self.name = name
        self.match = match
        self.action = action
    }

    /// The pause the rule parks at, when its action is `pause`.
    var pause: CrashPause? {
        guard case .pause(let pause) = action else {
            return nil
        }
        return pause
    }

    /// Whether the rule applies to `point`, reached for the `occurrence`-th time in the world.
    func matches(_ point: CrashPoint, occurrence: Int) -> Bool {
        guard name == point.name else {
            return false
        }
        switch (match, point.index) {
        case (.every, _): return true
        case (.index(let wanted), .at(let actual)): return wanted == actual
        case (.index, .none): return false
        case (.occurrence(let wanted), _): return wanted == occurrence
        }
    }
}

/// Which reaches of a point a scope rule matches.
package enum CrashScopeMatch: Sendable, Hashable {
    /// Every reach.
    case every
    /// Reaches of the point's own occurrence index `k` (`sync.afterSegment(k)`); never a point without an index.
    case index(Int)
    /// The world's `k`-th reach of the name, counting from 1 (how a generic boundary is singled out).
    case occurrence(Int)
}

/// What a matching scope rule does.
package enum CrashScopeAction: Sendable {
    /// `reach()` returns `.fail`: the caller throws its injected failure and its transaction rolls back.
    case fail
    /// The world dies here: the scope's halt handler runs, `reach()` returns `.fail`, and every later point of the
    /// world fails.
    case halt
    /// The reaching thread runs the observer with the boundary, at that instant and outside the scope's lock, then
    /// `reach()` returns `.proceed`: the world lives on. A crash matrix whose surviving state all lies under the root
    /// copies the root here as a `halt` would, so one run stands for a kill at every boundary (CR-W13-65). Like a halt
    /// handler, the observer must not reach a crash point.
    case observe(@Sendable (CrashBoundary) -> Void)
    /// The reaching thread parks until the test calls `release()`; then `reach()` returns `.proceed`.
    case pause(CrashPause)
}

/// A point at which code parks until the test lets it go (a member paused mid-operation while another acquires).
///
/// The reaching thread blocks, since `reach()` is synchronous and is often called inside a transaction body; a
/// paused point therefore holds one thread until it is released. Nothing here waits on a clock: the test awaits
/// `arrival()`, which resumes when the code parks, and `release()` lets every parked and later reach through.
///
/// ```swift
/// let pause = CrashPause()
/// scope.arm(CrashScopeRule(name: "send.afterPutBeforeRecord", match: .every, action: .pause(pause)))
/// let boundary = await pause.arrival()
/// pause.release()
/// ```
///
/// A parked reach keeps its task busy, so its activity is never quiescent while it is parked. A pause made with
/// `init(listedAs:)` instead lists the reaching task as parked at an external wait of that name until the release (the
/// release counts it busy again before the thread runs), so a test can wait, event-driven, for everything else of the
/// paused process to settle (`Activity.quiescent(waitingOnlyOn:)` with the name among the sources) before it acts.
package final class CrashPause: Sendable {
    /// Arrival, release and the tasks waiting for the arrival.
    private let state = Mutex(CrashPauseState())
    /// Parks reaching threads until the release.
    private let gate = NSCondition()
    /// The external wait a parked reach's task is listed under, absent when it stays busy.
    private let external: String?

    /// A pause that has not been reached; a reach parked at it keeps its task busy.
    package init() {
        external = nil
    }

    /// A pause that has not been reached; a reach parked at it lists its tracked task as parked at the external wait
    /// `source` until the release.
    package init(listedAs source: String) {
        external = source
    }

    /// The first boundary that parked here; suspends until one does. The wait is a tracked wait (backbone 3.7): a
    /// tracked caller is idle until the reaching thread hands it the boundary.
    package func arrival() async -> CrashBoundary {
        await TrackedContinuation.wait { (resumer: TrackedResumer<CrashBoundary, Never>) in
            let arrived: CrashBoundary? = state.withLock { pause in
                guard let boundary = pause.arrived else {
                    pause.waiters.append(resumer)
                    return nil
                }
                return boundary
            }
            if let arrived {
                resumer.resume(returning: arrived)
            }
        }
    }

    /// Lets every parked reach continue, and every later reach pass without parking. A listed reach's task is counted
    /// busy again here, before its thread can run.
    package func release() {
        state.withLock { pause in
            pause.released = true
            for token in pause.listed {
                token.unpark()
            }
            pause.listed = []
        }
        gate.lock()
        gate.broadcast()
        gate.unlock()
    }

    /// Whether the pause was released.
    package var isReleased: Bool {
        state.withLock { $0.released }
    }

    /// Parks the calling thread at `boundary` until the release; the first arrival wakes `arrival()`. A pause made with
    /// `init(listedAs:)` lists the calling tracked task as parked at its external wait first, so the arrival's waiters
    /// already find it parked.
    func park(at boundary: CrashBoundary) {
        let token = external == nil ? nil : ParkToken.current
        let waiters: [TrackedResumer<CrashBoundary, Never>] = state.withLock { pause in
            if let token, let external, !pause.released {
                token.park(external: external)
                pause.listed.append(token)
            }
            guard pause.arrived == nil else {
                return []
            }
            pause.arrived = boundary
            defer { pause.waiters = [] }
            return pause.waiters
        }
        for waiter in waiters {
            waiter.resume(returning: boundary)
        }
        gate.lock()
        while !isReleased {
            gate.wait()
        }
        gate.unlock()
    }
}

/// The mutable part of a pause.
private struct CrashPauseState {
    /// The first boundary that parked.
    var arrived: CrashBoundary?
    /// Whether the test released the pause.
    var released = false
    /// Tasks waiting in `arrival()`.
    var waiters: [TrackedResumer<CrashBoundary, Never>] = []
    /// The tasks of parked reaches listed at the pause's external wait, which the release counts busy again.
    var listed: [ParkToken] = []
}

/// The mutable part of a scope.
private struct CrashScopeState {
    /// Rules in arming order.
    var rules: [CrashScopeRule]
    /// Reaches per point name.
    var counts: [String: Int] = [:]
    /// Every reach while alive, in order.
    var reached: [CrashBoundary] = []
    /// Out-of-scope reaches under the world's root.
    var faults: [CrashScopeFault] = []
    /// Whether the world is alive.
    var life: CrashWorldLife = .alive
    /// The lock files the world's tasks took, weakly.
    var held: [WeakHeldLock] = []

    /// Counts `point` and decides what its reach does.
    mutating func step(_ point: CrashPoint) -> CrashScopeStep {
        switch life {
        case .alive: break
        case .halted, .abandoned: return .dead
        }
        let occurrence = counts[point.name, default: 0] &+ 1
        counts[point.name] = occurrence
        let boundary = CrashBoundary(point: point, occurrence: occurrence)
        reached.append(boundary)
        switch rules.last(where: { $0.matches(point, occurrence: occurrence) })?.action {
        case .none: return .proceed
        case .some(.fail): return .fail
        case .some(.halt):
            life = .halted(boundary)
            return .halt(boundary)
        case .some(.observe(let observer)): return .observe(observer, boundary)
        case .some(.pause(let pause)): return .pause(pause, boundary)
        }
    }
}

/// A lock file a world holds, kept weakly so the world never keeps a released lock's descriptor alive.
private struct WeakHeldLock {
    /// The lock, while its holder keeps it.
    weak var lock: (any WorldHeldLock)?
}

/// What abandoning a world lets go of, collected under the scope's lock and released after it.
private struct AbandonedWorld {
    /// The pauses armed in the scope.
    let pauses: [CrashPause]
    /// The lock files the world held.
    let locks: [any WorldHeldLock]
}

/// What one reach in a scope does, decided under the scope's lock and carried out after it.
private enum CrashScopeStep {
    /// No rule matched.
    case proceed
    /// A `fail` rule matched.
    case fail
    /// A `halt` rule matched at this boundary: run the halt handler, then fail.
    case halt(CrashBoundary)
    /// An `observe` rule matched at this boundary: run the observer, then proceed.
    case observe(@Sendable (CrashBoundary) -> Void, CrashBoundary)
    /// A `pause` rule matched: park, then proceed.
    case pause(CrashPause, CrashBoundary)
    /// The world was already halted.
    case dead
}

/// The scopes currently running a world, for the out-of-scope check of store boundaries.
///
/// A scope is live from the start to the end of its `withRules` or `withScope` body; the same scope may be entered
/// more than once (a world run again after a kill), so entries are counted.
enum CrashLiveWorlds {
    /// Live scopes and how many bodies entered each.
    private static let live = Mutex<[ObjectIdentifier: CrashLiveEntry]>([:])

    /// Marks `scope` live for one more body.
    static func enter(_ scope: CrashScope) {
        live.withLock { entries in
            let id = ObjectIdentifier(scope)
            entries[id] = CrashLiveEntry(scope: scope, bodies: (entries[id]?.bodies ?? 0) &+ 1)
        }
    }

    /// Ends one body of `scope`.
    static func leave(_ scope: CrashScope) {
        live.withLock { entries in
            let id = ObjectIdentifier(scope)
            guard let entry = entries[id] else {
                return
            }
            entries[id] = entry.bodies > 1 ? CrashLiveEntry(scope: scope, bodies: entry.bodies &- 1) : nil
        }
    }

    /// Records `point`, reached outside any scope, as a fault of every live world whose root holds `file`.
    static func recordUnscoped(_ point: CrashPoint, file: URL) {
        let owners = live.withLock { entries in entries.values.map(\.scope).filter { $0.owns(file) } }
        for owner in owners {
            owner.recordFault(point)
        }
    }
}

/// One live scope.
private struct CrashLiveEntry {
    /// The scope.
    let scope: CrashScope
    /// How many bodies run it.
    let bodies: Int
}
