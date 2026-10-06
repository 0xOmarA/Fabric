import Synchronization

/// Serialises the engine tests that arm the sync pipeline's crash points against every other engine test.
///
/// Crash points are armed process-wide (`CrashPoints.arm`), and Swift Testing runs suites in parallel in one
/// process, so an armed `sync.afterSegment` would also fail the engines of unrelated tests. Every engine test holds
/// the gate shared; a crash test holds it exclusively, so no other engine runs while its points are armed.
final class EngineTestGate: Sendable {
    /// The one gate of the test process.
    static let shared = EngineTestGate()

    /// Holders and waiters.
    private let state = Mutex(GateState())

    /// A gate nobody holds.
    private init() {}

    /// Runs `body` while holding the gate in `mode`.
    func run<Value: Sendable>(_ mode: GateMode, _ body: () async throws -> Value) async throws -> Value {
        await acquire(mode)
        do {
            let value = try await body()
            release(mode)
            return value
        } catch {
            release(mode)
            throw error
        }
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
enum GateMode: Equatable {
    /// With other ordinary engine tests.
    case shared
    /// Alone: crash points are armed.
    case exclusive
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
