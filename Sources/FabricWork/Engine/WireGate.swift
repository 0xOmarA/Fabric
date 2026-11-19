package import FabricCore
internal import FabricStore
internal import Synchronization

/// Which steps of one owner's engine have a request on the wire, and whether a new request may still leave (EI 1.34
/// "Account departure").
///
/// Every remote step passes its request through `admit` at FabricNet's start gate (`RequestStartGate`), the last moment
/// before a byte is written, and leaves once its step ended, its outcome recorded. A retirement's teardown closes the
/// gate (`close(settlingWithin:on:)`): from then on no request starts and the engine starts no step, and the requests
/// already on the wire get a short bound to finish and record their answers before the engine is stopped. A
/// deactivation whose 200 was on its way when another request had the device's end recorded is then recorded as
/// succeeded, as the server said, instead of being dropped with the owner.
///
/// ```swift
/// let wire = WireGate()
/// let engine = IntentEngine(..., wire: wire)
/// _ = await wire.close(settlingWithin: .seconds(5), on: time)   // the retirement's teardown, before the engine stops
/// ```
package final class WireGate: Sendable {
    /// The steps on the wire and whether the gate closed.
    private let state = Mutex(WireState())
    /// Notified whenever a step leaves the wire.
    private let left = WakeSignal()

    /// An open gate with nothing on the wire.
    package init() {}

    /// Whether the gate closed: no request starts and no step is started any more.
    package var isClosed: Bool {
        state.withLock { $0.closed }
    }

    /// The steps whose request may be on the wire now.
    package var onWire: Int {
        state.withLock { $0.onWire.count }
    }

    /// Lets `id`'s request leave now and counts it on the wire; false once the gate closed, so the request never starts.
    func admit(_ id: IntentID) -> Bool {
        state.withLock { state in
            guard !state.closed else {
                return false
            }
            state.onWire.insert(id)
            return true
        }
    }

    /// `id`'s step ended: a request of it that left is answered and recorded, or given up.
    func leave(_ id: IntentID) {
        let removed = state.withLock { $0.onWire.remove(id) != nil }
        if removed {
            left.notify()
        }
    }

    /// Closes the gate, then waits until no step is on the wire or `bound` passed on `time`'s continuous clock; true when
    /// every request on the wire ended in time.
    package func close(settlingWithin bound: Duration, on time: TimeSource) async -> Bool {
        state.withLock { $0.closed = true }
        return await withTrackedTaskGroup(in: time.activity, of: Bool.self) { group in
            group.addTask("work.wire.settled") { await self.settled() }
            group.addTask("work.wire.bound") {
                try? await time.continuous.sleep(for: bound)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Returns true once nothing is on the wire, false when the calling task is cancelled first.
    private func settled() async -> Bool {
        while !Task.isCancelled {
            let generation = left.generation
            if state.withLock({ $0.onWire.isEmpty }) {
                return true
            }
            await left.wait(since: generation)
        }
        return false
    }
}

/// The steps on the wire and whether the gate closed.
private struct WireState: Sendable {
    /// The steps whose request may be on the wire.
    var onWire: Set<IntentID> = []
    /// Whether the gate closed.
    var closed = false
}
