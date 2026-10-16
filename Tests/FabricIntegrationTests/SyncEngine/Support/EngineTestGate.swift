import Synchronization
import Testing

/// Serialises the engine tests that arm the sync pipeline's crash points against every other engine test.
///
/// Crash points are armed process-wide (`CrashPoints.arm`), and Swift Testing runs suites in parallel in one
/// process, so an armed `sync.afterSegment` would also fail the engines of unrelated tests. Every engine test holds
/// the gate shared; a crash test holds it exclusively, so no other engine runs while its points are armed.
///
/// A test takes the gate with the `engineGate` trait, before its time limit starts (see `EngineGateTrait`): a crash
/// test holds it for minutes, and a test that waited for it inside its own limit ran that limit out without doing
/// any of its own work. `EngineFixture.with` only checks that the test holds the gate in the mode it needs
/// (`EngineTestGate.held`), so it never waits inside the limit.
final class EngineTestGate: Sendable {
    /// The one gate of the test process.
    static let shared = EngineTestGate()

    /// The mode in which the running task holds the gate, set by `hold(_:_:)` and inherited by the tasks it starts;
    /// `nil` when it holds none.
    @TaskLocal static var held: GateMode?

    /// Holders and waiters.
    private let state = Mutex(GateState())

    /// A gate nobody holds; tests of the gate itself make their own.
    init() {}

    /// Runs `body` while holding the gate in `mode`, as the task's `held` gate.
    func hold<Value: Sendable>(_ mode: GateMode, _ body: () async throws -> Value) async throws -> Value {
        await acquire(mode)
        do {
            let value = try await Self.$held.withValue(mode) { try await body() }
            release(mode)
            return value
        } catch {
            release(mode)
            throw error
        }
    }

    /// Fails at once, without waiting, unless the running task holds the gate in a mode that covers `mode`.
    static func require(_ mode: GateMode) throws(EngineGateFailure) {
        guard let held else {
            throw .notHeld(needed: mode)
        }
        guard held.covers(mode) else {
            throw .heldTooWeakly(held: held, needed: mode)
        }
    }

    /// Callers waiting for the gate, for tests of the gate itself.
    var waitingCallers: Int {
        state.withLock { $0.waiting.count }
    }

    /// Waits until the gate admits `mode`.
    private func acquire(_ mode: GateMode) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let admitted = state.withLock { state -> Bool in
                if state.admits(mode) {
                    state.enter(mode)
                    return true
                }
                state.waiting.append(GateWaiter(mode: mode, continuation: continuation))
                return false
            }
            if admitted {
                continuation.resume()
            }
        }
    }

    /// Leaves the gate and admits the waiters it now can, in order.
    private func release(_ mode: GateMode) {
        let admitted = state.withLock { state -> [GateWaiter] in
            state.leave(mode)
            var admitted: [GateWaiter] = []
            while let next = state.waiting.first, state.free(for: next.mode) {
                state.waiting.removeFirst()
                state.enter(next.mode)
                admitted.append(next)
            }
            return admitted
        }
        admitted.forEach { $0.continuation.resume() }
    }
}

/// How a test holds the gate.
enum GateMode: Equatable, Sendable {
    /// With other ordinary engine tests.
    case shared
    /// Alone: crash points are armed.
    case exclusive

    /// Whether holding the gate in this mode serves a scenario that needs `needed`: an exclusive hold serves both.
    func covers(_ needed: GateMode) -> Bool {
        switch (self, needed) {
        case (.exclusive, _), (.shared, .shared): true
        case (.shared, .exclusive): false
        }
    }
}

/// Why an engine scenario refused to start.
enum EngineGateFailure: Error, Equatable {
    /// The test does not hold the engine gate: it lacks the `engineGate` trait, so waiting for the gate here would
    /// count against its time limit.
    case notHeld(needed: GateMode)
    /// The test holds the gate shared but the scenario arms crash points and needs it exclusively.
    case heldTooWeakly(held: GateMode, needed: GateMode)
}

/// Takes the engine gate for a test function before its time limit starts.
///
/// Swift Testing runs a test case's body, and every per-case trait scope, inside the case's `.timeLimit`; the scope
/// it runs once per test function lies outside those limits (as `ReservedServerSlots` uses for server slots). The
/// trait waits for the gate there and runs the function as a holder (`EngineTestGate.held`), so the wait behind a
/// crash test that holds the gate exclusively never counts against the test's limit.
///
/// Every test that runs an `EngineFixture` scenario carries it, beside `reservedServerSlots`:
///
/// ```swift
/// @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
/// func unencryptedLazySkeletonRoomNamesSendersOnDemand() async throws { ... }
/// ```
///
/// On a suite it reaches each test function. When a function gets the trait twice (from its suite and itself), the
/// strongest mode alone takes the gate: an exclusive hold nested in a shared one would wait for itself.
struct EngineGateTrait: TestTrait, SuiteTrait, TestScoping {
    /// The mode the test function holds the gate in.
    let mode: GateMode

    /// On a suite, the trait reaches every test function in it.
    var isRecursive: Bool { true }

    /// The scope of a test function as a whole (`testCase` is `nil`), and only for the strongest mode the function
    /// declares; a suite and a single case get none (a case's scope runs inside its limit).
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        switch (test.isSuite, testCase) {
        case (false, .none):
            return mode == Self.strongestMode(in: test.traits) ? self : nil
        case (true, _), (false, .some):
            return nil
        }
    }

    /// The mode the gate is taken in for a test function with `traits` (its suites' recursive traits included):
    /// exclusive when any engine-gate trait asks for it, else shared; `nil` when no trait asks for the gate.
    static func strongestMode(in traits: [any Trait]) -> GateMode? {
        let declared = traits.compactMap { ($0 as? EngineGateTrait)?.mode }
        if declared.contains(.exclusive) {
            return .exclusive
        }
        return declared.isEmpty ? nil : .shared
    }

    /// Holds the gate in `mode` while the test function runs; a function that already holds it (the same trait
    /// twice) runs as it is.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        if EngineTestGate.held != nil {
            try EngineTestGate.require(mode)
            try await function()
            return
        }
        try await EngineTestGate.shared.hold(mode) { try await function() }
    }
}

extension Trait where Self == EngineGateTrait {
    /// Holds the engine gate in `mode` for each test function it reaches, before its time limit starts.
    static func engineGate(_ mode: GateMode) -> Self {
        EngineGateTrait(mode: mode)
    }
}

/// The gate's holders and queue.
private struct GateState {
    /// Tests holding it shared.
    var shared = 0
    /// Whether a test holds it exclusively.
    var exclusive = false
    /// Tests waiting, in arrival order.
    var waiting: [GateWaiter] = []

    /// Whether a newcomer in `mode` may enter now; a waiting exclusive test blocks later shared entries, so it is
    /// never starved.
    func admits(_ mode: GateMode) -> Bool {
        free(for: mode) && waiting.isEmpty
    }

    /// Whether the holders leave room for `mode`, whoever waits.
    func free(for mode: GateMode) -> Bool {
        switch mode {
        case .shared: !exclusive
        case .exclusive: !exclusive && shared == 0
        }
    }

    /// Records an entry.
    mutating func enter(_ mode: GateMode) {
        switch mode {
        case .shared: shared += 1
        case .exclusive: exclusive = true
        }
    }

    /// Records a departure.
    mutating func leave(_ mode: GateMode) {
        switch mode {
        case .shared: shared -= 1
        case .exclusive: exclusive = false
        }
    }
}

/// One test waiting for the gate.
private struct GateWaiter {
    /// The mode it waits for.
    let mode: GateMode
    /// Its continuation.
    let continuation: CheckedContinuation<Void, Never>
}
